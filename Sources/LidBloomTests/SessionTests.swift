import Foundation
import LidBloomCore

@MainActor
func sessionTests(_ t: TestHarness) async {
    t.test("1.5 migrates absolute fallback brightness once and retains separate minimums") {
        var p = LightingPreferences()
        p.useDefault = false
        p.brightness = 0.75
        p.minimum = 0.15
        p.music.idleBrightness = 0.45
        var dict = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        dict.removeValue(forKey: "relativeFallback")
        dict.removeValue(forKey: "savedSoundMinimum")
        var converted = try LightingPreferences.load(JSONSerialization.data(withJSONObject: dict))
        t.expect(abs(converted.music.idleBrightness - 0.6) < 0.001)
        t.expectEqual(converted.soundMinimum, p.minimum)
        converted.soundMinimum = 0.55
        t.expectEqual(converted.minimum, p.minimum)
        let reread = try LightingPreferences.load(JSONEncoder().encode(converted))
        t.expectEqual(converted, reread)
        dict["battery"] = true
        var migrated: Data?
        let battery = try LightingPreferences.load(JSONSerialization.data(withJSONObject: dict), charge: 0.25) {
            migrated = $0
        }
        t.expectEqual(battery.music.idleBrightness, 1)
        guard let migrated else { return t.expect(false, "Migration was not saved") }
        let onNextLaunch = try LightingPreferences.load(migrated, charge: 1) { _ in
            t.expect(false, "Preset was migrated twice")
        }
        t.expectEqual(onNextLaunch, battery)
    }

    t.test("built-in display blackout suppresses a lid override while retaining the saved preference") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.closedLid = true
        p.display.rule = .builtIn
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        defer { s.finish() }
        t.expect(!s.mayKeepAwake && !f.controller.lightsWithLidClosed)
        s.preferences.display.musicBypass = true
        t.expect(!s.mayKeepAwake)
        s.preferences.effect = .sound
        t.expect(s.mayKeepAwake && f.controller.lightsWithLidClosed)
        s.preferences.display.rule = .system
        t.expect(s.mayKeepAwake && s.preferences.closedLid)
    }
    print("\nDefault, custom and Focus")
    t.test("launching, reading and quitting in Default leaves lighting alone") {
        let f = Fixture(direct: true)
        let s = LightingSession(controller: f.controller)
        s.start(focused: false)
        s.preferences.menuIcon = true
        s.refresh()
        s.wake()
        s.finish()
        t.expect(f.daemon.log.isEmpty)
        t.expect(f.daemon.mappingWrites.isEmpty)
    }

    t.test("Default restores the exact system mapping and preserves a steady preset") {
        let f = Fixture(direct: true)
        let original = [[0.0, 10.0], [123.0, 456.0]]
        f.daemon.setMapping(original)
        let s = LightingSession(controller: f.controller)
        s.start(focused: false)
        defer { s.finish() }
        s.preferences.brightness = 0.37
        s.preferences.useDefault = false
        t.expectEqual(f.daemon.mapping, LightEmitter.flatMapping)
        t.expectEqual(f.controller.brightness, 0.37)
        s.preferences.useDefault = true
        t.expectEqual(f.daemon.mapping, original)
        t.expectEqual(f.controller.brightness, 1)
        s.preferences.useDefault = false
        t.expectEqual(f.controller.brightness, 0.37)
        t.expectEqual(f.controller.effect, .none)
    }

    t.test("Focus mutes sound, survives wake, and restores the selected effect without a power write") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        p.music.source = .bass
        p.closedLid = true
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        defer { s.finish() }
        t.expect(f.sound.isListening)
        s.setFocus(true)
        f.daemon.elapse(0.5)
        t.expect(!s.lit && !s.mayKeepAwake && !f.sound.isListening)
        t.expect(f.daemon.level < 0.01)
        s.sleep()
        s.wake()
        t.expect(!s.setPower(true))
        s.setFocus(false)
        t.expect(s.lit && f.sound.isListening)
        t.expectEqual(s.preferences, p)
        t.expect(!f.daemon.log.contains { $0.hasPrefix("mode=") })
        s.preferences.useDefault = true
        t.expect(!f.sound.isListening)
        s.preferences.useDefault = false
        t.expect(f.sound.isListening)
        t.expectEqual(f.controller.animator?.music.source, .bass)
    }

    await t.test("power stays off across a mode change and Focus, then restores Custom") {
        let f = Fixture(backlightMode: 0, direct: true)
        let s = LightingSession(controller: f.controller)
        s.start(focused: true)
        defer { s.finish() }
        s.preferences.useDefault = false
        s.preferences.effect = .pulse
        s.setFocus(false)
        t.expect(!s.lit && f.daemon.log.isEmpty)
        t.expect(s.setPower(true))
        await s.waitForPower()
        t.expect(s.lit && f.controller.animator?.isPlaying == true)
        t.expectEqual(f.controller.effect, .pulse)
        t.expectEqual(f.controller.animator?.cycleSeconds, s.preferences.pulse)
        t.expect(s.setPower(false))
        await s.waitForPower()
        t.expect(!s.lit)
        t.expect(!f.controller.isUntiedFromDisplay)
    }

    t.test("settings edited while paused are recalled, including sound tuning") {
        let f = Fixture(direct: true)
        let s = LightingSession(controller: f.controller)
        s.start(focused: true)
        defer { s.finish() }
        let count = f.daemon.log.count
        s.preferences.useDefault = false
        s.preferences.effect = .sound
        s.preferences.music.source = .treble
        s.preferences.music.fadeOut = 0.43
        t.expectEqual(f.daemon.log.count, count)
        t.expect(!f.sound.isListening)
        s.setFocus(false)
        t.expect(f.sound.isListening)
        let encoded = try JSONEncoder().encode(s.preferences)
        let saved = try JSONDecoder().decode(LightingPreferences.self, from: encoded)
        t.expectEqual(saved, s.preferences)
        t.expectEqual(saved.music.fadeOut, 0.43)
    }

    await t.test("a failed switch shows the actual hardware state") {
        let f = Fixture(direct: true)
        f.daemon.acceptsChanges = false
        let s = LightingSession(controller: f.controller)
        s.start(focused: false)
        t.expect(s.setPower(false))
        await s.waitForPower()
        t.expect(s.lit && s.error != nil)
        s.finish()
    }
}

@MainActor
func musicTests(_ t: TestHarness) {
    print("\nAudio response")
    // All samples are synthetic. The tests never open a process tap.
    func measure(_ source: MusicSource, hz: Double, frames: Int = 70, silence: Int = 0,
                 sensitivity: Double = 0.73, decay: Double = 0.28) -> Double {
        var filter = BandMeter(sampleRate: 48000)
        var response = MusicResponse()
        var config = MusicSettings()
        config.source = source
        config.sensitivity = sensitivity
        config.fadeOut = decay
        for i in 0..<(frames + silence) {
            var buffer = MusicEnergy()
            for j in 0..<480 {
                let t = Double(i * 480 + j) / 48000
                filter.add(i < frames ? 0.25 * sin(2 * .pi * hz * t) : 0, to: &buffer)
            }
            response.add(buffer, seconds: 0.01, settings: config)
        }
        return response.loudness
    }

    t.test("bass rejects a high tone, treble rejects a low one") {
        t.expect(measure(.bass, hz: 60) > 0.9)
        t.expect(measure(.bass, hz: 9000) < 0.1)
        t.expect(measure(.treble, hz: 60) < 0.1)
        t.expect(measure(.treble, hz: 9000) > 0.9)
    }
    t.test("Beat reacts to an attack and fades while a sustained note plays") {
        t.expect(measure(.beat, hz: 400, frames: 3) > 0.9)
        t.expect(measure(.beat, hz: 400) < 0.05)
        t.expect(measure(.volume, hz: 400) > 0.9)
    }
    t.test("the sensitivity and fade controls alter the light") {
        let quick = measure(.beat, hz: 100, frames: 5, silence: 20, decay: 0.08)
        let slow = measure(.beat, hz: 100, frames: 5, silence: 20, decay: 0.9)
        t.expect(slow > quick + 0.35)
        t.expect(measure(.bass, hz: 440, sensitivity: 1) > measure(.bass, hz: 440, sensitivity: 0) + 0.3)
    }
    t.test("every mode rests in silence") {
        for mode in MusicSource.allCases {
            t.expectEqual(measure(mode, hz: 0), 0)
        }
    }
}

@MainActor
func morseModeTests(_ t: TestHarness) async {
    t.test("Morse is a saved mode directly before Sound and waits for Play") {
        t.expectEqual(LogoEffect.allCases, [.none, .breathe, .pulse, .heartbeat, .morse, .sound])
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .morse
        let saved = try JSONDecoder().decode(LightingPreferences.self, from: JSONEncoder().encode(p))
        let f = Fixture(direct: true, timeDriven: true)
        let s = LightingSession(controller: f.controller, preferences: saved)
        s.start(focused: false)
        defer { s.finish() }
        t.expectEqual(f.controller.effect, .morse)
        t.expect(!s.sendingMorse && f.controller.morse == nil && !f.sound.isListening)
        s.toggleMorse("💡", loops: false)
        t.expect(!s.sendingMorse)
        s.toggleMorse("SOS", loops: true)
        t.expect(s.sendingMorse)
        t.expect(f.controller.morse?.loops == true)
        s.preferences.effect = .sound
        t.expect(!s.sendingMorse && f.controller.morse == nil && f.sound.isListening)
        s.preferences.effect = .morse
        t.expect(!f.sound.isListening && f.controller.morse == nil)
    }

    await t.test("a single message and Stop both return to steady Morse standby") {
        let f = Fixture(direct: true, timeDriven: true)
        let s = LightingSession(controller: f.controller)
        s.start(focused: false)
        defer { s.finish() }
        s.preferences.useDefault = false
        s.preferences.effect = .morse
        s.toggleMorse("E", loops: false)
        t.expect(s.sendingMorse)
        for _ in 0..<1500 where s.sendingMorse || f.controller.animator?.isAnimating == true {
            await Task.yield()
        }
        t.expect(!s.sendingMorse && f.controller.morse == nil)
        t.expectEqual(f.controller.effect, .morse)
        t.expect(abs(f.daemon.level - LogoAnimator.level(forBrightness: s.preferences.brightness)) < 0.05)
        s.toggleMorse("A", loops: true)
        s.toggleMorse("A", loops: true)
        t.expect(!s.sendingMorse && f.controller.morse == nil)
        s.toggleMorse("B", loops: true)
        s.setFocus(true)
        s.setFocus(false)
        t.expect(!s.sendingMorse && f.controller.morse == nil)
        t.expectEqual(f.controller.effect, .morse)
    }
}
