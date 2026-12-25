import Foundation
import LidBloomCore

/// A simulated PROLED MacBook Pro, modelled on how the real one behaves: the LED follows
/// the `LEBacklightMode` default immediately, but the NVRAM copy keeps its value from boot.
final class SimulatedMac: HardwareReading, @unchecked Sendable {
    /// The root `com.apple.CoreBrightness` `LEBacklightMode` value, `nil` when deleted.
    var backlightMode: Int?
    var hasLogo = true
    /// The built-in display: off while it sleeps and while the lid is closed.
    var displayAwake = true
    var externalDisplayAwake = false
    /// Whether an external display is connected; `nil` goes by whether one is awake.
    var externalDisplayConnected: Bool?
    /// What corebrightnessd is currently applying.
    private var appliedOn: Bool
    /// The NVRAM copy, written at boot and not again during the session.
    let nvramCopy: String

    init(backlightMode: Int? = nil) {
        self.backlightMode = backlightMode
        appliedOn = backlightMode != 0
        nvramCopy = appliedOn ? "true" : "false"
    }

    func nvramValue(forKey key: String) -> Data? {
        hasLogo && key == LogoHardware.nvramKey ? Data(nvramCopy.utf8) : nil
    }

    func serviceProperties(named name: String) -> [String: Any]? {
        guard hasLogo, name == LogoHardware.pwmDeviceName else { return nil }
        return ["enabled": appliedOn && displayAwake, "high-period": 201, "low-period": 759]
    }

    func isBuiltInDisplayAwake() -> Bool? { displayAwake }
    func isExternalDisplayAwake() -> Bool? { externalDisplayAwake }
    func hasExternalDisplay() -> Bool? { externalDisplayConnected ?? externalDisplayAwake }
}

/// A stand-in for corebrightnessd's light emitter module. It logs every change it's sent,
/// using the real key names, so tests can check the exact sequence. Like the real one, it
/// ignores a `DisplayLogicalState` it's already in, a fade started with a huge duration doesn't
/// move (which is how a level is held), and reading `DisplayLogicalState` gives the last value
/// sent to anything, even if that was only the keyboard. While the logo has been told the lid is
/// closed (`ClamshellUpdate`), it fades out and stays dark whatever `DisplayLogicalState` says, and
/// `CBClamshellState` reads the lid as the daemon itself last saw it (`moveLid(closed:)`). A change
/// that leaves the logo heading where it was (to dark, for a closed lid) starts no fade, so a hold
/// heading for dark survives the lid closing, as on the real Mac.
///
/// Fades move in one of two ways. By default each read moves them a step (`stepPerRead`).
/// With `timeDriven` (and `stepPerRead = 0`), time passing moves them instead, at the real
/// hardware's speed: `Fixture` passes it every sleep through `FakeClock.onSleep`. Like the real
/// one, a time-driven fade moves in frames (`frameInterval`), counted from when it started, so a
/// new fade first moves a frame after it's started and stops where its last frame put it.
@MainActor
final class FakeDaemon: LightEmitterService {
    var mode = 2
    var fadeDuration = 0.0
    /// The fade level (`LEPWMState.Factor`), and the `DisplayLogicalState` it's heading for.
    var level = 1.0
    var state = 2
    /// How far the level moves toward 0 or 1 each time it's read during a fade.
    /// 1 jumps straight there.
    var stepPerRead = 1.0
    /// When true, `elapse(_:)` moves a fade along the hardware's curve.
    var timeDriven = false
    /// How often a time-driven fade moves: measured as about every 17.5 ms, and a restarted fade
    /// first moved 18–20 ms after it was started. 0 moves it continuously.
    var frameInterval = 0.0175
    /// When set, the time to each next frame comes from here instead (the real frames come
    /// 12–19 ms apart).
    var frameIntervals: (() -> Double)?
    private var lastFrame = 0.0
    private var nextFrame = 0.0
    /// The time passed through `elapse(_:)` so far.
    private(set) var time = 0.0
    /// When set, `elapse(_:)` adds the level here every millisecond.
    var trace: [(time: Double, level: Double)]?
    /// Each change sent, as in `log`, with the time it was sent.
    var timeline: [(time: Double, entry: String)] = []
    /// The highest level seen since the test set it.
    var peak = 0.0
    /// The `DisplayLogicalState` the keyboard backlight follows, which is dark on 1.
    var keyboardState = 2
    private(set) var keyboardPower = 2
    private(set) var panelPower = 2
    private(set) var logoPower = 2
    /// How long a rise from dark (a level of exactly 0) is held back before it starts (time-driven
    /// mode): the real daemon's display-ready gate waits for the display to show a frame, which
    /// took up to 0.17 s with an idle screen. 0 by default.
    var riseDelay = 0.0
    /// The lid as corebrightnessd's own lid handling last saw it (`CBClamshellState`), or `nil`
    /// for a macOS without the key.
    var lidClosed: Bool? = false
    /// The lid as the logo's module and the keyboard were last told (`ClamshellUpdate`).
    private(set) var logoToldLidClosed = false
    private(set) var keyboardToldLidClosed = false
    /// The lid as the displays' own modules (brightness, True Tone) were last told.
    private(set) var displaysToldLidClosed = false
    /// Whether the keyboard backlight is lit: it's dark on Blank, or once told the lid is closed.
    var isKeyboardLit: Bool { keyboardPower == 2 && keyboardState == 2 && !keyboardToldLidClosed }
    private var lastStateSent = 2
    private var isMoving = false
    /// The time-driven fade in progress: where it started, how long it takes, how long it has run.
    private var fade: (from: Double, length: Double, elapsed: Double)?
    /// `LEPWMState.AppliedNits`: the display's brightness mapped to logo nits, kept between limits
    /// that come from the ambient light, or `nil` for a macOS that doesn't say. Turning the display
    /// down lowers it.
    var appliedNits: Double?
    /// `LEPWMState.MaxNitsRestriction`: the most `appliedNits` can be in this light, which it is with
    /// the display at full brightness.
    var maxNits: Double?
    var minNits: Double?
    /// The light the logo gives, in nits (leaving out the daemon's fixed multiplier): the applied nits
    /// scaled by the fade level.
    var nits: Double { (effectiveAppliedNits ?? 1) * level }

    /// `LEPWMBrightnessNitsMapping` as last written, or `nil` for a macOS without the key.
    private(set) var mapping: [[Double]]?
    /// Every mapping written, in order.
    private(set) var mappingWrites: [[[Double]]] = []
    /// Whether the mapping in effect is a flat one. Like the real daemon, a mapping written takes effect
    /// only at the next change of the display's nits (`displayNitsChanged()`).
    private var flatNits: Double?
    var isFlatInEffect: Bool { flatNits != nil }
    var builtInDisplayNits: Double?
    var effectiveAppliedNits: Double? {
        guard let flatNits else { return appliedNits }
        return min(max(flatNits, minNits ?? 0), maxNits ?? flatNits)
    }

    /// Starts the daemon with a mapping already in effect (its own, or a flat one a run left).
    func setMapping(_ mapping: [[Double]]?) {
        self.mapping = mapping
        displayNitsChanged()
    }

    /// The display's nits changed: the mapping last written takes effect.
    func displayNitsChanged() {
        flatNits = mapping.flatMap { LightEmitter.isFlat($0) ? $0[0][1] : nil }
    }

    /// How many times the display's brightness was written back as it is (`DisplayBrightness.rewrite()`).
    private(set) var displayRewrites = 0
    /// When false, writing the display's brightness back doesn't make the mapping take (as with no
    /// DisplayServices); it's taken at the next `displayNitsChanged()`.
    var rewriteAppliesMapping = true
    var rewriteReportsSuccess = false

    /// The display's brightness written back as it is: like the real daemon, it takes the mapping.
    func rewriteDisplayBrightness() -> Bool {
        displayRewrites += 1
        if rewriteAppliesMapping { displayNitsChanged() }
        return rewriteAppliesMapping || rewriteReportsSuccess
    }

    /// When false, every change is rejected (as if the client API stopped working).
    var acceptsChanges = true
    /// When false, changes are accepted but have no effect.
    var appliesChanges = true
    var log: [String] = []
    /// Every key read, in order.
    var keysRead: [String] = []

    var lit: Bool { level >= 0.999 }
    // The daemon latches the duration when the fade starts. A later override
    // controls the next ramp, independent of the one in flight.
    var isHolding: Bool { (fade?.length ?? 0) >= 1e6 }
    private(set) var brightnessZero = false
    /// Where the logo is heading: lit on Unblank, unless it has been told the lid is closed.
    private var end: Double { !brightnessZero && logoPower == 2 && state == 2 && !logoToldLidClosed ? 1 : 0 }

    /// With the native curve, zero blocks relighting even after DidWake.
    /// The flat curve was already in effect in the working Hot Corner trace.
    func beginHotCornerSleep() {
        displayPower(3)
        builtInDisplayNits = 0
        brightnessZero = !isFlatInEffect
        state = 0
    }

    func endHotCornerSleep() {
        brightnessZero = false
        state = 2
        displayPower(2)
    }

    func displayPower(_ value: Int) {
        let heading = end
        keyboardPower = value
        panelPower = value
        logoPower = value
        if heading != end { startFade() }
    }

    /// The fade duration the daemon uses when it's set to 0 (automatic).
    static let automaticFadeDuration = 0.3

    /// The hardware's fade curve, a critically damped spring fitted to the measurements in
    /// docs/corebrightnessd.md: the share of the way covered after `s` of the fade's duration.
    static func progress(_ s: Double) -> Double {
        let k = 6.51
        return s >= 1 ? 1 : 1 - (1 + k * s) * exp(-k * s)
    }

    /// Puts the logo at a level, as if a fade had stopped there.
    func setHeld(at level: Double, state: Int) {
        self.level = level
        self.state = state
        lastStateSent = state
        isMoving = false
        fade = nil
        peak = level
    }

    /// The lid really opening or closing (with an external display, so the Mac stays awake):
    /// corebrightnessd tells every module.
    func moveLid(closed: Bool) {
        lidClosed = closed
        keyboardToldLidClosed = closed
        displaysToldLidClosed = closed
        tellLogo(lidClosed: closed)
    }

    private func tellLogo(lidClosed closed: Bool) {
        let heading = end
        logoToldLidClosed = closed
        if end != heading { startFade() }
    }

    /// A new fade starts from rest, wherever the last one had got to.
    private func startFade() {
        isMoving = fadeDuration < 1e6
        let delay = level <= 0 && end == 1 ? riseDelay : 0
        fade = (from: level, length: fadeDuration > 0 ? fadeDuration : Self.automaticFadeDuration, elapsed: -delay)
        lastFrame = 0
        nextFrame = frameIntervals?() ?? 0
        if stepPerRead >= 1 { advance(by: 1) }
    }

    /// Time passing (time-driven mode only). A fade started at the hold duration moves too,
    /// but far too slowly to see.
    func elapse(_ seconds: Double) {
        let steps = trace == nil ? 1 : max(1, Int((seconds / 0.001).rounded(.up)))
        for _ in 0..<steps { run(for: seconds / Double(steps)) }
    }

    private func run(for seconds: Double) {
        time += seconds
        defer { trace?.append((time, level)) }
        guard timeDriven, var fade else { return }
        fade.elapsed += seconds
        // Held back (`riseDelay`): it starts once that's over.
        guard fade.elapsed > 0 else { self.fade = fade; return }
        // Where its last frame put it, until it reaches the end at its duration.
        var frames = frameInterval > 0 ? (fade.elapsed / frameInterval + 1e-9).rounded(.down) * frameInterval
            : fade.elapsed
        if let frameIntervals {
            while fade.elapsed + 1e-9 >= nextFrame { lastFrame = nextFrame; nextFrame += frameIntervals() }
            frames = lastFrame
        }
        let s = fade.elapsed >= fade.length ? 1 : frames / fade.length
        level = fade.from + (end - fade.from) * Self.progress(s)
        peak = max(peak, level)
        self.fade = s >= 1 ? nil : fade
    }

    func value(forKey key: String) -> Any? {
        keysRead.append(key)
        switch key {
        case "LEBacklightMode": return NSNumber(value: mode)
        case "DisplayLogicalState": return NSNumber(value: lastStateSent)
        case "CBClamshellState": return lidClosed.map { NSNumber(value: $0) }
        case "LEPWMBrightnessNitsMapping": return mapping.map { $0.map { $0.map { NSNumber(value: $0) } } }
        case "LEPWMState":
            advance(by: stepPerRead)
            var state: [String: Any] = ["Factor": NSNumber(value: level)]
            if let flatNits { state["PWMNitsPreRestriction"] = NSNumber(value: flatNits) }
            if let applied = effectiveAppliedNits { state["AppliedNits"] = NSNumber(value: applied) }
            if let maxNits { state["MaxNitsRestriction"] = NSNumber(value: maxNits) }
            if let minNits { state["MinNitsRestriction"] = NSNumber(value: minNits) }
            return state
        default: return nil
        }
    }

    func setValue(_ value: NSNumber, forKey key: String) -> Bool {
        switch key {
        case "LEBacklightMode": log.append("mode=\(value.intValue)")
        case "LEPWMFactorFadeDuration": log.append("fade=\(value.doubleValue)")
        case "DisplayLogicalState": log.append(value.intValue == 1 ? "blank" : value.intValue == 2 ? "unblank" : "state=\(value)")
        default: log.append("\(key)=\(value)")
        }
        timeline.append((time, log[log.count - 1]))
        guard acceptsChanges else { return false }
        guard appliesChanges else { return true }
        switch key {
        case "LEBacklightMode": mode = value.intValue
        case "DisplayPowerStateEvent": displayPower(value.intValue)
        case "LEPWMFactorFadeDuration": fadeDuration = value.doubleValue
        case "DisplayLogicalState":
            lastStateSent = value.intValue
            keyboardState = value.intValue
            guard value.intValue != state else { break }
            let heading = end
            state = value.intValue
            if end != heading { startFade() }
        case "ClamshellUpdate":
            keyboardToldLidClosed = value.boolValue
            displaysToldLidClosed = value.boolValue
            tellLogo(lidClosed: value.boolValue)
        default: break
        }
        return true
    }

    func setKeyboardValue(_ value: NSNumber, forKey key: String) {
        switch key {
        case "DisplayPowerStateEvent": keyboardPower = value.intValue
        case "DisplayLogicalState":
            keyboardState = value.intValue
            lastStateSent = value.intValue
        case "ClamshellUpdate":
            log.append("keyboard ClamshellUpdate=\(value)")
            timeline.append((time, log[log.count - 1]))
            keyboardToldLidClosed = value.boolValue
        default: break
        }
    }

    func setObject(_ value: AnyObject, forKey key: String) -> Bool {
        guard key == "LEPWMBrightnessNitsMapping", mapping != nil, acceptsChanges,
              let pairs = value as? [[NSNumber]]
        else { return false }
        mapping = pairs.map { $0.map(\.doubleValue) }
        mappingWrites.append(mapping!)
        return true
    }

    func setDisplaysValue(_ value: NSNumber, forKey key: String) {
        if key == "DisplayPowerStateEvent" { panelPower = value.intValue; return }
        guard key == "ClamshellUpdate" else { return }
        log.append("displays ClamshellUpdate=\(value)")
        timeline.append((time, log[log.count - 1]))
        displaysToldLidClosed = value.boolValue
    }

    private func advance(by step: Double) {
        guard isMoving, step > 0 else { return }
        level = end > level ? min(end, level + step) : max(end, level - step)
        peak = max(peak, level)
        if level == end { isMoving = false; fade = nil }
    }
}

/// Records sleeps and lets them return straight away, after handing the time slept to
/// `onSleep` (which moves a time-driven `FakeDaemon`). Like `Task.sleep`, it throws if the
/// task is cancelled. After `budget` sleeps it throws too, which ends an effect loop so tests
/// can inspect what it did.
@MainActor
final class FakeClock {
    var slept: [Double] = []
    var budget = Int.max
    /// The total time slept so far, by every task.
    private(set) var now = 0.0
    var onSleep: (@MainActor (Double) -> Void)?
    /// When true, a sleep cancelled once its time has passed (in `onSleep`, or while it waits for
    /// the main actor) returns normally, as the real `Task.sleep` does. By default it throws,
    /// which ends loops sooner.
    var returnsWhenCancelledLate = false

    func sleep(_ seconds: Double) async throws {
        try Task.checkCancellation()
        slept.append(seconds)
        budget -= 1
        if budget < 0 { throw CancellationError() }
        now += seconds
        onSleep?(seconds)
        await Task.yield()
        if !returnsWhenCancelledLate { try Task.checkCancellation() }
    }
}

/// A stand-in for the sound the Mac plays, so tests never tap the real audio. Its loudness is `level`,
/// or `script` evaluated at `time` (the fake daemon's), for beats.
@MainActor
final class FakeSound: SoundLevelSource {
    var level = 0.0
    var script: ((Double) -> Double)?
    var time: @MainActor () -> Double = { 0 }
    /// Thrown by `start()`, e.g. without permission to hear the sound.
    var error: Error?
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var isListening = false

    func start() throws {
        if let error { throw error }
        starts += 1
        isListening = true
    }

    func stop() {
        if isListening { stops += 1 }
        isListening = false
    }

    var capturePaused = false
    var captureError: SoundError?
    private(set) var retryCount = 0
    private(set) var listening = ListeningMode.automatic
    func configure(_ settings: MusicSettings) { listening = settings.listening }
    func updateCapture() throws {
        if let captureError { throw captureError }
    }
    func retryCapture() {
        retryCount += 1
        capturePaused = false
    }

    var activityOverride: Bool?
    var hasAudio: Bool { activityOverride ?? (loudness > 0.001) }
    var loudness: Double { script?(time()) ?? level }
}

/// A stand-in for the internal battery, so tests never read the real one.
@MainActor
final class FakeBattery {
    /// From 0 to 1, or `nil` when it can't be read.
    var charge: Double? = 1
    var reads = 0
    /// Whether it's charging, or `nil` when that (and whether it's plugged in) can't be read.
    var isCharging: Bool? = false
    /// Whether the Mac is plugged in. `nil` means exactly while it's charging.
    var isPluggedIn: Bool?
    /// How many times the charging light read the power.
    var chargingReads = 0
}

/// Keeps the display's own brightness mapping in memory, so tests never touch the app's preferences.
@MainActor
final class MemoryMappingStore: MappingStore {
    var mapping: [[Double]]?
}

/// Holds the controller's waits that aren't animation (for charging to start after a plug-in) until
/// `fire()`, so they neither return at once nor move the fake clock, as `FakeClock`'s sleeps do.
@MainActor
final class FakeTimer {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The length of every wait asked for.
    private(set) var requested: [Double] = []
    var pending: Int { waiting.count }

    func sleep(_ seconds: Double) async throws {
        requested.append(seconds)
        await withCheckedContinuation { waiting.append($0) }
        try Task.checkCancellation()
    }

    /// Ends every wait. A cancelled one then throws, as `Task.sleep` does.
    func fire() {
        let ending = waiting
        waiting = []
        for wait in ending { wait.resume() }
    }
}

@MainActor
struct Fixture {
    let mac: SimulatedMac
    let daemon: FakeDaemon
    let clock: FakeClock
    let battery = FakeBattery()
    let sound = FakeSound()
    let timer = FakeTimer()
    let mappings = MemoryMappingStore()
    let controller: LogoController

    /// `direct: true` gives the controller a (fake) corebrightnessd to control the logo through.
    /// `timeDriven: true` makes its fades move as the controller sleeps, at the hardware's speed.
    init(backlightMode: Int? = nil, direct: Bool = false,
         timeDriven: Bool = false) {
        mac = SimulatedMac(backlightMode: backlightMode)
        daemon = FakeDaemon()
        daemon.mode = backlightMode == 0 ? 0 : 2
        if timeDriven {
            daemon.timeDriven = true
            daemon.stepPerRead = 0
        }
        let clock = FakeClock()
        clock.onSleep = { [daemon] in daemon.elapse($0) }
        self.clock = clock
        sound.time = { [daemon] in daemon.time }
        controller = LogoController(
            reader: LogoStatusReader(hardware: mac),
            emitter: direct ? LightEmitter(service: daemon, clock: { [daemon] in daemon.time }) : nil,
            sleep: { try await clock.sleep($0) },
            batteryCharge: { [battery] in
                battery.reads += 1
                return battery.charge
            },
            powerState: { [battery] in
                battery.chargingReads += 1
                guard let charging = battery.isCharging else { return nil }
                return Battery.PowerState(isPluggedIn: battery.isPluggedIn ?? charging, isCharging: charging,
                                          isFull: (battery.charge ?? 0) >= 1)
            },
            wait: { [timer] in try await timer.sleep($0) },
            soundSource: sound,
            mappingStore: mappings,
            rewriteDisplayBrightness: { [daemon] in daemon.rewriteDisplayBrightness() }
        )
    }
}

@MainActor
func controllerTests(_ t: TestHarness) async {
    await t.test("a missing client cannot modify the system") {
        let fixture = Fixture()
        do {
            _ = try await fixture.controller.set(.off)
            t.expect(false, "expected unavailable")
        } catch LidBloomError.unavailable {}
        t.expectEqual(fixture.controller.status().setting, .on)
    }
}
