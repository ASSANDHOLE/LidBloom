import Foundation
import Observation

/// Power lives in macOS. The saved custom preset and the selected mode are
/// independent of that switch and of the temporary Focus override.
public struct LightingPreferences: Equatable, Codable, Sendable {
    public var useDefault = true
    public var menuIcon = false
    public var closedLid = false
    public var brightness = 0.7
    public var effect = LogoEffect.none
    public var fade = 0.6
    public var breathe = 4.8
    public var pulse = 1.7
    public var heartbeat = 1.6
    public var music = MusicSettings()
    public var minimum = 0.0
    private var savedSoundMinimum: Double? = 0
    public var soundMinimum: Double {
        get { savedSoundMinimum ?? minimum }
        set { savedSoundMinimum = newValue }
    }
    private var relativeFallback: Bool? = true
    public var battery = false
    public var charging = false
    // Older presets used a display-independent peak. Missing means opt out.
    private var savedMacOSLimit: Bool?
    public var limitToMacOS: Bool {
        get { savedMacOSLimit ?? false }
        set { savedMacOSLimit = newValue ? true : nil }
    }
    // Absent in 1.5.x presets. Keep the previous sleep behavior until opted in.
    private var savedDisplayPolicy: DisplayPolicy?
    public var display: DisplayPolicy {
        get { savedDisplayPolicy ?? DisplayPolicy() }
        set { savedDisplayPolicy = newValue }
    }

    public init() {}

    /// 1.5 saved a fixed idle setting capped by the current peak. Preserve the
    /// visible level on upgrade, then let it follow subsequent peak changes.
    public static func load(_ data: Data, charge: Double? = nil,
                            saveMigration: ((Data) -> Void)? = nil) throws -> Self {
        var p = try JSONDecoder().decode(Self.self, from: data)
        let original = p
        if p.relativeFallback != true {
            let peak = p.battery ? (charge ?? p.brightness) : p.brightness
            p.music.idleBrightness = min(1, max(0.01, p.music.idleBrightness / max(0.01, peak)))
            p.relativeFallback = true
        }
        if p.savedSoundMinimum == nil { p.soundMinimum = p.minimum }
        if p != original, let saveMigration { saveMigration(try JSONEncoder().encode(p)) }
        return p
    }

    public var cycle: Double? {
        duration(for: effect)
    }

    /// The exception is available only for an explicit display-off rule.
    var allowsMusicBypass: Bool {
        !useDefault && effect == .sound && display.rule != .system && display.musicBypass
    }

    public var lidRuleAllowsLighting: Bool {
        display.rule != .builtIn || allowsMusicBypass
    }

    public func duration(for lighting: LogoEffect) -> Double? {
        switch lighting {
        case .breathe: breathe
        case .pulse: pulse
        case .heartbeat: heartbeat
        default: nil
        }
    }
}

@MainActor @Observable
public final class LightingSession {
    public let controller: LogoController
    public private(set) var powered: Bool
    public private(set) var available: Bool
    public private(set) var focused = false
    public private(set) var switching = false
    public private(set) var activeBrightness = 1.0
    private var charging = false
    public var chargingEffect: Bool {
        charging && !sendingMorse && !displayPaused && !musicOnly &&
            (preferences.effect != .sound || quietLight == .breathe)
    }
    public private(set) var quietLight: QuietLight?
    public private(set) var capturePaused = false
    public private(set) var sendingMorse = false
    public var error: String?
    public var preferences: LightingPreferences {
        didSet {
            guard oldValue != preferences else { return }
            persist(preferences)
            if started, !switching { apply(previous: oldValue) }
            changed?()
        }
    }
    @ObservationIgnored public var changed: (() -> Void)?
    @ObservationIgnored private let persist: (LightingPreferences) -> Void
    @ObservationIgnored private var started = false
    @ObservationIgnored private var hasCustom = false
    @ObservationIgnored private var blackout = false
    @ObservationIgnored private var switchTask: Task<Void, Never>?
    @ObservationIgnored private var macAsleep = false
    @ObservationIgnored private var screensAsleep = false
    @ObservationIgnored private var lastDisplays: DisplaySnapshot?
    private var screenLighting = ScreenLighting.normal

    public init(controller: LogoController, preferences: LightingPreferences = .init(),
                persist: @escaping (LightingPreferences) -> Void = { _ in }) {
        self.controller = controller
        self.preferences = preferences
        self.persist = persist
        let status = controller.status()
        powered = status.setting == .on
        available = status.isSupported && status.source == .daemon
        controller.onSoundFailed = { [weak self] error in
            // A failed tap already falls back to steady in LogoAnimator.
            Task { @MainActor in
                guard let self, self.preferences.effect == .sound, self.controller.effect != .sound else { return }
                self.error = error.localizedDescription
                self.preferences.effect = .none
            }
        }
        controller.onMorseEnded = { [weak self] in self?.sendingMorse = false }
        controller.animator?.onQuietLightChanged = { [weak self] in self?.quietLight = $0 }
        controller.animator?.onCapturePaused = { [weak self] in self?.capturePaused = $0 }
    }

    public func start(focused: Bool) {
        guard !started else { return }
        started = true
        self.focused = focused
        apply()
        changed?()
    }

    public var lit: Bool { powered && !focused && available }
    public var customActive: Bool { lit && !preferences.useDefault }
    public var displayPaused: Bool { screenLighting == .dark }
    public var musicOnly: Bool { screenLighting == .sound }
    public var mayKeepAwake: Bool {
        customActive && !displayPaused && !macAsleep && preferences.closedLid &&
            preferences.lidRuleAllowsLighting && controller.canLightWithLidClosed
    }

    public func retryCapture() {
        guard customActive, capturePaused, preferences.effect == .sound else { return }
        controller.animator?.retryCapture()
    }

    public func setFocus(_ value: Bool) {
        guard value != focused else { return }
        focused = value
        if started && !switching { apply() }
        changed?()
    }

    public func updatePowerSource() {
        if customActive && !displayPaused && !macAsleep { controller.batteryDidChange() }
        updateIndicators()
    }

    private func updateIndicators() {
        activeBrightness = customActive ? controller.brightness : preferences.brightness
        charging = customActive && controller.animator?.standInEffect == .breathe
    }

    private func readPower() -> Bool {
        let status = controller.status()
        let direct = status.isSupported && status.source == .daemon
        let on = status.setting == .on
        guard direct != available || on != powered else { return false }
        available = direct
        powered = on
        return true
    }

    public func refresh() {
        guard started, !switching, !macAsleep else { return }
        if readPower() {
            apply()
            changed?()
        } else if preferences.display.rule != .system && lastDisplays != controller.displays(sleepReported: screensAsleep) {
            apply()
            changed?()
        } else if customActive && !displayPaused {
            controller.maintainBrightnessMapping()
            updateIndicators()
        }
    }

    /// UI requests show their requested power immediately. Serialize the fades,
    /// then pick up any mode/Focus changes made while a fade was in flight.
    @discardableResult
    public func setPower(_ on: Bool) -> Bool {
        guard started, available, !focused, !switching, !macAsleep else { return false }
        guard powered != on else { return true }
        switching = true
        powered = on
        let original = preferences
        if on && !original.useDefault && screenLighting == .normal { configureCustom() }
        controller.switchFadeDuration = original.useDefault ? 0.3 : original.fade
        changed?()
        switchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.controller.set(on ? .on : .off)
            } catch {
                self.error = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            let actual = self.controller.status().setting == .on
            self.powered = actual
            self.switching = false
            self.switchTask = nil
            if !actual || self.focused || original != self.preferences || on != actual || self.preferences.display.rule != .system {
                self.apply()
            }
            self.changed?()
        }
        return true
    }

    public func waitForPower() async { await switchTask?.value }

    private func configureCustom() {
        defer { updateIndicators() }
        let p = preferences
        hasCustom = true
        controller.animator?.cycleSeconds = p.cycle
        controller.animator?.idleCycleSeconds = p.duration(for: p.music.idle.effect)
        controller.animator?.chargingCycleSeconds = p.breathe
        controller.animator?.soundMinimumFraction = p.soundMinimum
        controller.animator?.music = p.music
        controller.animator?.minimumFraction = p.minimum
        controller.animator?.transitionDuration = max(0.01, p.fade)
        controller.switchFadeDuration = p.fade
        controller.start(brightness: p.brightness, effect: p.effect, followsBattery: p.battery,
                         lightsWithLidClosed: p.closedLid && p.lidRuleAllowsLighting,
                         breathesWhileCharging: p.charging && !musicOnly,
                         limitToMacOS: p.limitToMacOS, musicBypass: p.allowsMusicBypass)
    }

    private func desiredLighting(for displays: DisplaySnapshot) -> ScreenLighting {
        let p = preferences
        guard p.display.applies(builtInAwake: displays.builtIn, externalAwake: displays.external) else { return .normal }
        guard customActive, p.allowsMusicBypass,
              !displays.lidClosed || (p.closedLid && controller.canLightWithLidClosed)
        else { return .dark }
        return .sound
    }

    private func apply(previous old: LightingPreferences? = nil, displayEvent: Bool = false) {
        guard !macAsleep else { return }
        defer { updateIndicators() }
        guard available else {
            controller.animator?.pause()
            return
        }
        let p = preferences
        let track = p.display.rule != .system || screenLighting != .normal
        let displays = track ? controller.displays(sleepReported: screensAsleep) : nil
        let wanted = displays.map { desiredLighting(for: $0) } ?? .normal
        let screenChanged = wanted != screenLighting || (wanted != .normal && (displayEvent || lastDisplays != displays))
        lastDisplays = displays
        if screenChanged, let displays {
            screenLighting = wanted
            controller.setScreenLighting(wanted, displays: displays, powerAsleep: screensAsleep)
            sendingMorse = false
        }
        if displayPaused { return }
        if focused && powered {
            if !blackout || screenChanged {
                controller.animator?.stopMorse()
                sendingMorse = false
                controller.pauseForFocus()
                blackout = true
            }
            return
        }
        if !powered || p.useDefault {
            if hasCustom || blackout || screenChanged { controller.useSystemLighting() }
            hasCustom = false
            blackout = false
            sendingMorse = false
            return
        }
        let resuming = blackout
        blackout = false
        guard let old, hasCustom, !resuming, !screenChanged else { configureCustom(); return }
        guard let animator = controller.animator else { return }
        if p.limitToMacOS != old.limitToMacOS || (p.limitToMacOS && p.allowsMusicBypass != old.allowsMusicBypass) {
            controller.setBrightnessLimit(p.limitToMacOS, musicBypass: p.allowsMusicBypass)
        }
        animator.idleCycleSeconds = p.duration(for: p.music.idle.effect)
        animator.chargingCycleSeconds = p.breathe
        animator.soundMinimumFraction = p.soundMinimum
        if p.closedLid != old.closedLid || p.lidRuleAllowsLighting != old.lidRuleAllowsLighting {
            controller.setLightsWithLidClosed(p.closedLid && p.lidRuleAllowsLighting)
        }
        if p.music != old.music { animator.music = p.music }
        if p.fade != old.fade {
            controller.switchFadeDuration = p.fade
            animator.transitionDuration = max(0.01, p.fade)
        }
        if p.brightness != old.brightness { controller.setBrightness(p.brightness) }
        if p.battery != old.battery { controller.setFollowsBattery(p.battery) }
        if p.charging != old.charging { controller.setBreathesWhileCharging(p.charging && !musicOnly) }
        if p.effect != old.effect || p.cycle != old.cycle || p.minimum != old.minimum {
            animator.cycleSeconds = p.cycle
            animator.minimumFraction = p.minimum
            controller.setEffect(p.effect)
            sendingMorse = false
        }
    }

    public func toggleMorse(_ message: String, loops: Bool) {
        if sendingMorse {
            controller.stopMorse()
            sendingMorse = false
        } else if customActive, !displayPaused, !macAsleep, preferences.effect == .morse, !switching {
            sendingMorse = controller.playMorse(message, loops: loops)
        }
    }

    /// The display can sleep while audio continues. Actual Mac sleep always
    /// suspends everything, regardless of the music exception.
    public func screensDidSleep() {
        guard !macAsleep else { return }
        screensAsleep = true
        if preferences.display.rule == .system {
            if hasCustom || blackout || switching { controller.displayDidSleep() }
        } else {
            apply(displayEvent: true)
        }
        changed?()
    }

    public func sleep() {
        macAsleep = true
        if available && screenLighting == .sound {
            controller.setScreenLighting(.dark, displays: controller.displays(sleepReported: true), powerAsleep: true)
            screenLighting = .dark
            sendingMorse = false
        }
        if hasCustom || blackout || switching || displayPaused { controller.displayDidSleep() }
    }

    /// A cable, lid, or screen configuration change is not a system wake.
    public func screensChanged() {
        guard started, !macAsleep, available, !switching else { return }
        if screenLighting != .normal || preferences.display.rule != .system {
            apply(displayEvent: true)
        } else if blackout && !focused {
            apply()
        } else if focused && powered {
            controller.pauseForFocus()
        } else if customActive {
            controller.displayDidWake()
        }
        updateIndicators()
        changed?()
    }

    public func wakeStarted() {
        screensAsleep = false
        macAsleep = false
        controller.screenWakeStarted()
    }

    public func wake() {
        wakeStarted()
        guard started, !switching else { return }
        if readPower() {
            apply(displayEvent: true)
            changed?()
            return
        }
        screensChanged()
    }

    public func finish() {
        started = false
        switchTask?.cancel()
        if screenLighting != .normal {
            controller.setScreenLighting(.normal, displays: controller.displays(sleepReported: screensAsleep),
                                         powerAsleep: screensAsleep)
        }
        if hasCustom || blackout || switching { controller.useSystemLighting() }
    }
}
