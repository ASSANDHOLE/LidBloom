import Foundation

/// An animation for the logo, built from the LED's own hardware fades.
public enum LogoEffect: String, CaseIterable, Codable, Sendable {
    case none
    case breathe
    case pulse
    case heartbeat
    /// A steady light until Play is pressed. Never transmit a saved message at launch.
    case morse
    /// The logo follows the sound the Mac is playing (see `SoundFollower`). Not a cycle of steps: the
    /// animator drives it from a `SoundLevelSource`.
    case sound

    public var title: String {
        switch self {
        case .none: "Steady"
        case .breathe: "Breathe"
        case .pulse: "Pulse"
        case .heartbeat: "Heartbeat"
        case .morse: "Morse"
        case .sound: "Sound"
        }
    }

    public var duration: Double { cycle.reduce(0) { $0 + $1.fade + $1.hold } }

    /// One cycle of the effect, repeated while it plays.
    ///
    /// To the eye, a rise from dark looks about twice as fast as a fall from lit over the same
    /// time, so rises are longer than falls, with short holds at the top. These are starting
    /// values, still to be tuned by eye on the MacBook.
    public var cycle: [FadeStep] {
        switch self {
        case .none, .morse, .sound:
            []
        case .breathe:
            // Slow and soft, like the old MacBook sleep light.
            [FadeStep(lit: false, fade: 2.0, hold: 0.5), FadeStep(lit: true, fade: 3.5, hold: 0.3)]
        case .pulse:
            [FadeStep(lit: false, fade: 0.7, hold: 0.1), FadeStep(lit: true, fade: 1.2, hold: 0.15)]
        case .heartbeat:
            // Two quick beats from dark, then a rest (about 1.55 s a cycle).
            [FadeStep(lit: true, fade: 0.12, hold: 0.05), FadeStep(lit: false, fade: 0.18, hold: 0.08),
             FadeStep(lit: true, fade: 0.12, hold: 0.05), FadeStep(lit: false, fade: 0.5, hold: 0.45)]
        }
    }

    /// The cycle, turned to start with its first step toward lit (`true`) or toward dark.
    public func cycle(startingLit lit: Bool) -> [FadeStep] {
        let steps = cycle
        let start = steps.firstIndex { $0.lit == lit } ?? 0
        return Array(steps[start...] + steps[..<start])
    }
}

/// Fade to dark or lit over `fade` seconds, then wait `hold` seconds.
public struct FadeStep: Equatable, Sendable {
    public var lit: Bool
    public var fade: Double
    public var hold: Double

    public init(lit: Bool, fade: Double, hold: Double) {
        self.lit = lit
        self.fade = fade
        self.hold = hold
    }
}

/// Animates the logo: plays the chosen effect, or holds it at the chosen brightness.
@MainActor
public final class LogoAnimator {
    public typealias Sleep = @Sendable (Double) async throws -> Void

    private let emitter: LightEmitter
    private let isDisplayAwake: @MainActor () -> Bool
    private let sleep: Sleep
    /// The sound the Mac is playing, for the Sound effect. `nil` where it can't be heard (before
    /// macOS 14.2), and the effect isn't offered.
    private let soundSource: SoundLevelSource?
    private var task: Task<Void, Never>?
    private var isAdjusting = false {
        didSet { updateActivity() }
    }
    /// Held while animating (see `updateActivity()`).
    private var activity: NSObjectProtocol?

    /// The chosen effect. It keeps its value while paused (e.g. the logo is off or the display sleeps).
    public private(set) var effect: LogoEffect = .none
    /// An effect that plays in place of the chosen one while it's set: Breathe while the battery charges
    /// (`LogoController.breathesWhileCharging`). The chosen effect keeps its value, and comes back when
    /// this is cleared. Setting it starts nothing: the next `resume()` plays it.
    public var standInEffect: LogoEffect?
    /// Sound keeps listening during charging. Breathe runs as its silent
    /// fallback so returning audio can take over without reopening the tap.
    public var activeEffect: LogoEffect { effect == .sound ? .sound : (standInEffect ?? effect) }
    /// The Morse message being sent, if any. While it's set it takes the place of the effect, which
    /// keeps its value and comes back when the message is done or stopped.
    public private(set) var morse: MorseMessage?
    /// Called when `morse` ends by itself: a message sent once has finished, or was interrupted (the
    /// logo turned off, the display slept). Not called for `stopMorse()`.
    public var onMorseEnded: (@MainActor () -> Void)?
    /// Whether an effect (or a Morse message) is playing.
    public private(set) var isPlaying = false {
        didSet { updateActivity() }
    }
    /// Whether an effect is playing or the logo is fading to the chosen brightness.
    public var isAnimating: Bool { isPlaying || isAdjusting }

    /// Whether the Sound effect can be offered: there's a source for the sound.
    public var canFollowSound: Bool { soundSource != nil }
    /// Called when the Sound effect can't start (no permission to hear the sound, see `SoundError`). The
    /// effect is then `.none` again, and the logo fades to the chosen brightness.
    public var onSoundFailed: (@MainActor (Error) -> Void)?
    public var onCapturePaused: ((Bool) -> Void)?
    private var capturePaused = false {
        didSet { if oldValue != capturePaused { onCapturePaused?(capturePaused) } }
    }

    public func retryCapture() {
        guard capturePaused, activeEffect == .sound, morse == nil else { return }
        soundSource?.retryCapture()
    }
    /// How often the Sound effect looks at the sound and the logo: a little less often than the daemon
    /// moves the logo (every 17.5 ms), so each write has taken effect by the next look.
    static let soundTick = 0.03

    /// How bright the logo glows (with no effect) or peaks (with one), from 0 (dimmest) to 1.
    public var brightness: Double = 1 {
        didSet { brightness = min(max(brightness, 0), 1) }
    }

    /// How long a change of brightness takes to fade, e.g. while the slider moves.
    public var brightnessFadeDuration = 0.25
    /// How long the logo takes to settle at the chosen brightness after an effect stops, a wake or
    /// a launch. Slower than the slider, so coming back from dark doesn't snap on.
    public var transitionDuration = 0.8

    public init(emitter: LightEmitter, isDisplayAwake: @escaping @MainActor () -> Bool, sleep: @escaping Sleep,
                soundSource: SoundLevelSource? = nil) {
        self.emitter = emitter
        self.isDisplayAwake = isDisplayAwake
        self.sleep = sleep
        self.soundSource = soundSource
    }

    /// The logo's fade level for a brightness: never quite dark, and perceptually even
    /// (the eye is more sensitive to changes when the logo is dim).
    public static func level(forBrightness brightness: Double) -> Double {
        let b = min(max(brightness, 0), 1)
        return b >= 1 ? 1 : 0.02 + 0.98 * b * b
    }

    /// The fade level for the current brightness.
    public var level: Double { Self.level(forBrightness: brightness) * idleScale }

    // A capped Sound session supplies the last measured ceiling. Zero means
    // it began asleep and must wait for a valid panel reading before lighting.
    var musicCeilingNits: Double?
    private var idleScale = 1.0

    public var minimumFraction = 0.0
    public var soundMinimumFraction = 0.0
    public var chargingCycleSeconds: Double?
    public var cycleSeconds: Double?
    public var music = MusicSettings() {
        didSet { soundSource?.configure(music) }
    }
    public var idleCycleSeconds: Double?
    public var onQuietLightChanged: ((QuietLight?) -> Void)?
    private struct IdlePlan: Equatable {
        let light: QuietLight
        let brightness: Double
        let scale: Double
        let minimum: Double
        let cycle: Double?
    }
    private var idlePlan: IdlePlan?
    private var idleAnimator: LogoAnimator?

    /// The tap stays with the parent. A child without a sound source can play
    /// the normal hardware fades while the parent watches for returning audio.
    private func startIdleLight(scale: Double) {
        let charging = standInEffect == .breathe
        let plan = IdlePlan(light: charging ? .breathe : music.idle,
                            brightness: charging ? brightness : brightness * min(1, max(0, music.idleBrightness)),
                            scale: scale,
                            minimum: minimumFraction, cycle: charging ? chargingCycleSeconds : idleCycleSeconds)
        guard plan != idlePlan else { return }
        idleAnimator?.pause()
        let child = LogoAnimator(emitter: emitter, isDisplayAwake: isDisplayAwake, sleep: sleep)
        child.brightness = plan.brightness
        child.idleScale = plan.scale
        child.minimumFraction = plan.minimum
        child.cycleSeconds = plan.cycle
        child.transitionDuration = 0.45
        child.select(plan.light.effect)
        idlePlan = plan
        idleAnimator = child
        onQuietLightChanged?(plan.light)
        child.resume()
    }

    private func endIdleLight() {
        guard let child = idleAnimator else { return }
        child.pause()
        idleAnimator = nil
        idlePlan = nil
        onQuietLightChanged?(nil)
    }

    /// Chooses an effect without starting it.
    public func select(_ effect: LogoEffect) {
        self.effect = effect
    }

    /// Starts (or restarts) the active effect (the chosen one, or its stand-in), or with no effect, fades
    /// to the chosen brightness. An effect starts with the step that leads away from where the logo is:
    /// a rise when it's dark (e.g. just turned on), a fall when it's lit (e.g. relit by a wake).
    public func resume() {
        let effect = activeEffect
        // The sound source is kept listening when the Sound effect carries on, e.g. after a wake.
        cancel(keepingSound: morse == nil && effect == .sound)
        if let morse {
            playMorse(morse)
        } else if effect == .none || effect == .morse {
            adjustBrightness(over: transitionDuration)
        } else if effect == .sound {
            playSound()
        } else {
            let isDark = (emitter.fadeLevel ?? 1) < level / 2
            let duration = standInEffect == .breathe ? chargingCycleSeconds : cycleSeconds
            let scale = (duration ?? effect.duration) / effect.duration
            play(effect.cycle(startingLit: isDark).map {
                FadeStep(lit: $0.lit, fade: $0.fade * scale, hold: $0.hold * scale)
            })
        }
    }

    /// Sends `message` in Morse, replacing the effect until it's done (once) or stopped (a loop). Call
    /// only while the logo is lit and the display is awake, as for `resume()`. Returns false, changing
    /// nothing, if the message has no character Morse can send.
    @discardableResult
    public func startMorse(_ message: MorseMessage) -> Bool {
        guard MorseCode.canSend(message.text) else { return false }
        morse = message
        resume()
        return true
    }

    /// Forgets the Morse message, without starting anything else: the caller resumes, or not.
    public func stopMorse() {
        morse = nil
    }

    /// Switches the loop of the Morse message being sent, without restarting it: on, it carries on
    /// after this pass; off, it ends after it.
    public func setMorseLoops(_ loops: Bool) {
        morse?.loops = loops
    }

    private func playMorse(_ message: MorseMessage) {
        // From dark, with a word gap first, so the first dot can't be mistaken for the logo going out.
        let isDark = (emitter.fadeLevel ?? 1) < 0.05
        let leadIn = isDark ? [] : [FadeStep(lit: false, fade: 0.3, hold: 7 * MorseCode.unit)]
        // At full brightness: both ends are plain hardware fades, with no easing to stretch the timing.
        play(MorseCode.steps(for: message.text), leadIn: leadIn, peak: 1)
    }

    /// Applies a new brightness. A playing effect picks it up at its next step.
    public func brightnessDidChange() {
        guard !isPlaying else { return }
        // A fade already under way follows the newest value, so dragging a slider doesn't
        // restart the fade at every step.
        if !isAdjusting { adjustBrightness(over: brightnessFadeDuration) }
    }

    /// Stops animating, leaving the logo as it is, e.g. because it's being turned off or the
    /// display went to sleep.
    public func pause() {
        cancel()
        endMorseUnlessLooping()
    }

    /// Stops animating and hands the logo back to the system, fully lit, e.g. before quitting.
    /// The chosen effect and brightness are kept.
    public func reset() {
        cancel()
        endMorseUnlessLooping()
        emitter.restore(displayAwake: isDisplayAwake())
    }

    /// A message sent once has ended without being stopped: let the owner know.
    private func endMorseUnlessLooping() {
        guard let morse, !morse.loops else { return }
        self.morse = nil
        onMorseEnded?()
    }

    /// Plays `leadIn` once, then `cycle` over and over: an effect until it's stopped, a Morse message
    /// (which has a `peak`) while its loop is on, which can be switched while it plays. Lit steps go to
    /// `peak`, or the chosen brightness without one. A message that ends (its loop off at the end of
    /// a pass) is cleared, and what was there before resumes (the effect or the brightness).
    private func play(_ cycle: [FadeStep], leadIn: [FadeStep] = [], peak: Double? = nil) {
        isPlaying = true
        let cycleHold = cycle.reduce(0) { $0 + $1.hold }
        task = Task { [weak self] in
            // Easing onto a peak below full takes longer than the step's fade. The time it ran over
            // is taken from the holds that follow, as far as they go, so the cycle keeps its length:
            // Heartbeat's short holds can't absorb its beats' easing, but its rest can.
            var owed = 0.0
            var steps = leadIn + cycle
            playing: while true {
                for step in steps {
                    guard let self, !Task.isCancelled else { return }
                    // The display can go away without a sleep notification, e.g. when the lid is
                    // closed with an external display attached. Stop until the next wake.
                    guard self.isDisplayAwake() else { break playing }
                    do {
                        // Morse code (which has a `peak`) keeps every flash and gap its length, timed
                        // from when the logo moves: a rise corebrightnessd holds back delays the rest
                        // of the message, rather than cutting a dot short or squeezing the next gap.
                        let exact = peak != nil
                        let took = try await self.emitter.timedFade(to: step.lit ? peak ?? self.level : (exact ? 0 : self.minimumFraction * self.level),
                                                                    over: step.fade, sleep: self.sleep,
                                                                    waitingForRise: exact)
                        if exact {
                            try await self.sleep(step.hold)
                            continue
                        }
                        owed = min(owed + max(0, took - step.fade), cycleHold)
                        let hold = max(0, step.hold - owed)
                        owed -= step.hold - hold
                        try await self.sleep(hold)
                    } catch {
                        break playing
                    }
                }
                guard peak == nil || self?.morse?.loops == true else {
                    // Done. (Cancelled at the last moment: whoever cancelled has taken over.)
                    guard let self, !Task.isCancelled else { return }
                    if self.morse?.loops == false {
                        self.morse = nil
                        self.onMorseEnded?()
                    }
                    self.resume() // replaces this task, which then ends as a cancelled one
                    return
                }
                steps = cycle
            }
            if let self, !Task.isCancelled { self.endMorseUnlessLooping() }
            self?.taskDidEnd()
        }
    }

    /// Follows the sound (see `SoundFollower`) until stopped. If the sound can't be heard, the effect is
    /// dropped and the owner told (`onSoundFailed`).
    private func playSound() {
        guard let soundSource else { return soundFailed(SoundError.unsupportedSystem) }
        do {
            try soundSource.start()
        } catch {
            return soundFailed(error)
        }
        isPlaying = true
        task = Task { [weak self] in
            var follower = SoundFollower()
            var lastAudio: Double?
            var previousRates: (Double, Double)?
            while let self, !Task.isCancelled, self.isDisplayAwake() {
                do {
                    try soundSource.updateCapture()
                } catch {
                    self.endIdleLight()
                    soundSource.stop()
                    self.capturePaused = false
                    self.taskDidEnd()
                    self.soundFailed(error)
                    return
                }
                self.capturePaused = soundSource.capturePaused
                let time = self.emitter.currentTime
                let audible = !self.capturePaused && soundSource.hasAudio
                if audible { lastAudio = time }
                let musicOnly = self.emitter.screenLighting == .sound
                if musicOnly {
                    // The full-mix meter spans short sample gaps. Do not use
                    // the fallback delay, fallback effect or minimum light here.
                    self.endIdleLight()
                    let play = audible && self.musicCeilingNits != 0
                    if self.emitter.setScreenMusicPlaying(play) {
                        follower = SoundFollower()
                    }
                    if !play {
                        do { try await self.sleep(Self.soundTick) } catch { break }
                        continue
                    }
                }
                // Start in the fallback if Sound was selected while already quiet.
                // Only wait for the grace period after we've actually heard audio.
                let quiet = !audible && (lastAudio.map { time - $0 >= self.music.idleDelay } ?? true)
                let fallback = !musicOnly && quiet && (self.music.idle != .dark || self.standInEffect == .breathe)
                let frame = fallback && self.musicCeilingNits == nil ? nil :
                    self.emitter.soundFrame(ceiling: self.musicCeilingNits)
                if fallback {
                    self.startIdleLight(scale: frame?.scale ?? (self.musicCeilingNits == nil ? 1 : 0))
                } else if let frame {
                    let now = frame.factor
                    let rates = (self.music.maxRise, self.music.maxFall)
                    let retime = previousRates.map { $0 != rates } ?? false
                    previousRates = rates
                    let returning = self.idleAnimator != nil
                    if returning || retime {
                        self.endIdleLight()
                        if returning || follower.motion != .still { self.emitter.holdNow() }
                        follower = SoundFollower()
                    }
                    // A dim idle light can already be inside the normal motion
                    // deadband when the user switches the fallback to Dark.
                    let peak = self.level * frame.scale
                    follower.deadband = quiet || peak == 0 ? 0.001 : min(0.05, peak * 0.12)
                    // Leave room for the follower's normal stopping tolerance
                    // when a cap is being enforced below the hardware minimum.
                    let safePeak = frame.scale < 1 ? max(0, peak - follower.deadband) : peak
                    let floor = musicOnly ? 0 : safePeak * self.soundMinimumFraction
                    let target = quiet ? 0 : floor + follower.level(forLoudness: soundSource.loudness, peak: safePeak - floor)
                    switch follower.decide(now: now, target: target) {
                    case .none: break
                    case .hold: self.emitter.holdNow()
                    case let .move(up, target, time):
                        self.emitter.move(up: up, from: now, toward: target, in: time,
                                          maxRate: up ? rates.0 : rates.1)
                    }
                }
                do { try await self.sleep(Self.soundTick) } catch { break }
            }
            // The display went away (or the sleep failed): stop listening, as a pause does.
            guard let self, !Task.isCancelled else { return }
            self.endIdleLight()
            self.capturePaused = false
            soundSource.stop()
            self.taskDidEnd()
        }
    }

    private func soundFailed(_ error: Error) {
        effect = .none
        onSoundFailed?(error)
        if emitter.screenLighting != .normal {
            emitter.setScreenMusicPlaying(false)
            return
        }
        adjustBrightness(over: transitionDuration)
    }

    /// Fades to the chosen brightness over `duration`. A fade follows changes made meanwhile
    /// (a slider being dragged), and anything it couldn't follow gets a new fade, at the
    /// slider's speed.
    private func adjustBrightness(over duration: Double) {
        isAdjusting = true
        task = Task { [weak self] in
            var applied: Double?
            var duration = duration
            while let self, !Task.isCancelled, applied != self.level {
                do {
                    applied = try await self.emitter.fade(following: { self.level }, over: duration, sleep: self.sleep)
                } catch {
                    break
                }
                duration = self.brightnessFadeDuration
            }
            self?.taskDidEnd()
        }
    }

    /// Holds off App Nap while animating: its timer coalescing would make fades stop late and
    /// effects lose their rhythm. The Mac can still sleep.
    private func updateActivity() {
        if isAnimating, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Animating the Apple logo")
        } else if !isAnimating, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    /// Clears up after a task that stopped by itself. A running task is only ever replaced or
    /// stopped through `cancel()`, which has already done this, so a cancelled one leaves it.
    private func taskDidEnd() {
        guard !Task.isCancelled else { return }
        task = nil
        isPlaying = false
        isAdjusting = false
    }

    /// Stops whatever is animating, and stops listening to the sound unless the Sound effect is about to
    /// carry on (`keepingSound`).
    private func cancel(keepingSound: Bool = false) {
        endIdleLight()
        if !keepingSound { capturePaused = false }
        task?.cancel()
        task = nil
        isPlaying = false
        isAdjusting = false
        if !keepingSound { soundSource?.stop() }
    }
}
