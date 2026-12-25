import Foundation
import LidBloomCore

@MainActor
private func timed(_ f: Fixture, _ duration: Double = 0.6) async {
    let deadline = f.clock.now + duration
    for _ in 0..<3000 {
        if f.clock.now >= deadline { break }
        if f.controller.animator?.isAnimating != true {
            f.daemon.elapse(max(0, deadline - f.clock.now))
            break
        }
        await Task.yield()
    }
}

@MainActor
func displayPolicyTests(_ t: TestHarness) async {
    print("\nDisplay-off rules and music bypass")

    for acknowledged in [false, true] {
        t.test("a missed brightness rewrite is retried until the applied curve matches, acknowledged = \(acknowledged)") {
            let f = Fixture(direct: true, timeDriven: true)
            f.daemon.setMapping(LightEmitter.defaultMapping)
            f.daemon.maxNits = 800
            f.daemon.builtInDisplayNits = 140
            f.controller.setBrightnessLimit(true, musicBypass: true)
            defer { f.controller.restoreNormalLighting() }
            t.expectEqual(f.daemon.effectiveAppliedNits, 150)
            f.daemon.rewriteAppliesMapping = false
            f.daemon.rewriteReportsSuccess = acknowledged
            f.daemon.builtInDisplayNits = 50
            f.daemon.displayNitsChanged()
            f.controller.maintainBrightnessMapping()
            t.expectEqual(f.daemon.effectiveAppliedNits, 150)
            f.daemon.rewriteAppliesMapping = true
            f.controller.maintainBrightnessMapping()
            t.expectEqual(f.daemon.effectiveAppliedNits, 45.37)
            let count = f.daemon.displayRewrites
            f.controller.maintainBrightnessMapping()
            t.expectEqual(f.daemon.displayRewrites, count)
            t.expectEqual(f.daemon.mappingWrites.count, 2)
        }
    }

    await t.test("the 250 ms music timer recovers from a missed rewrite without a manual refresh") {
        let f = Fixture(direct: true, timeDriven: true)
        f.daemon.setMapping(LightEmitter.defaultMapping)
        f.daemon.maxNits = 800
        f.daemon.builtInDisplayNits = 140
        f.controller.setBrightnessLimit(true, musicBypass: true)
        defer { f.controller.restoreNormalLighting() }
        f.daemon.rewriteAppliesMapping = false
        f.daemon.builtInDisplayNits = 50
        f.daemon.displayNitsChanged()
        // Wait for each actual timer event, allowing slow build machines to catch up.
        for _ in 0..<150 where f.daemon.displayRewrites < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        t.expectEqual(f.daemon.displayRewrites, 2)
        t.expectEqual(f.daemon.effectiveAppliedNits, 150)
        f.daemon.rewriteAppliesMapping = true
        for _ in 0..<150 where f.daemon.displayRewrites < 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        t.expectEqual(f.daemon.effectiveAppliedNits, 45.37)
        t.expectEqual(f.daemon.mappingWrites.count, 2)
        t.expectEqual(f.daemon.displayRewrites, 3)
    }

    t.test("the native macOS curve recovers after a failed rewrite on leaving Music only") {
        let f = Fixture(direct: true, timeDriven: true)
        f.daemon.setMapping(LightEmitter.defaultMapping)
        f.daemon.maxNits = 800
        f.daemon.builtInDisplayNits = 140
        f.controller.setBrightnessLimit(true, musicBypass: true)
        defer { f.controller.restoreNormalLighting() }
        f.daemon.rewriteAppliesMapping = false
        f.controller.setBrightnessLimit(true)
        t.expect(f.daemon.isFlatInEffect)
        f.daemon.rewriteAppliesMapping = true
        f.controller.maintainBrightnessMapping()
        t.expect(!f.daemon.isFlatInEffect)
        t.expectEqual(f.daemon.mapping, LightEmitter.defaultMapping)
    }

    await t.test("a cold start with a sleeping panel cannot light Sound using a stale unlimited curve") {
        let f = Fixture(direct: true, timeDriven: true)
        f.daemon.setMapping(LightEmitter.flatMapping)
        f.mappings.mapping = LightEmitter.defaultMapping
        f.daemon.maxNits = 800
        f.daemon.builtInDisplayNits = 0
        f.mac.displayAwake = false
        f.mac.externalDisplayAwake = true
        f.sound.level = 1
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        p.brightness = 1
        p.limitToMacOS = true
        p.display.rule = .builtIn
        p.display.musicBypass = true
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        await timed(f, 1)
        s.refresh()
        t.expectEqual(f.daemon.nits, 0)
        t.expectEqual(f.daemon.displayRewrites, 0)
        t.expectEqual(f.daemon.mapping, LightEmitter.defaultMapping)
        f.mac.displayAwake = true
        f.daemon.builtInDisplayNits = 140
        s.wake()
        await timed(f, 1)
        t.expect(f.daemon.nits > 130 && f.daemon.nits <= 150)
    }

    await t.test("Music only reduces pulse level when ambient light raises the sleeping LED minimum") {
        let f = Fixture(direct: true, timeDriven: true)
        f.daemon.setMapping(LightEmitter.defaultMapping)
        f.daemon.maxNits = 800
        f.daemon.builtInDisplayNits = 140
        f.sound.level = 1
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        p.brightness = 1
        p.limitToMacOS = true
        p.display.rule = .all
        p.display.musicBypass = true
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        await timed(f)
        let rewrites = f.daemon.displayRewrites
        f.daemon.beginHotCornerSleep()
        f.mac.displayAwake = false
        f.daemon.displayPower(4)
        s.screensDidSleep()
        await timed(f)
        t.expectEqual(f.daemon.nits, 150)
        f.daemon.minNits = 300
        await timed(f, 2)
        t.expect(f.daemon.nits > 0 && f.daemon.nits <= 150, "observed \(f.daemon.nits) nits")
        f.daemon.minNits = 20
        await timed(f, 2)
        t.expectEqual(f.daemon.nits, 150)
        t.expectEqual(f.daemon.displayRewrites, rewrites)
    }

    for rule in [DisplayRule.all, .builtIn] {
        await t.test("Hot Corner during Sound holds the last awake macOS ceiling · \(rule)") {
            let f = Fixture(direct: true, timeDriven: true)
            let curve = [[0.0, 0.0], [100, 120], [200, 300], [600, 1000]]
            f.daemon.setMapping(curve)
            f.daemon.builtInDisplayNits = 150
            f.daemon.maxNits = 800
            f.daemon.appliedNits = 210
            f.sound.level = 1
            var p = LightingPreferences()
            p.useDefault = false
            p.limitToMacOS = true
            p.effect = .sound
            p.brightness = 1
            p.display.rule = rule
            p.display.musicBypass = true
            let s = LightingSession(controller: f.controller, preferences: p)
            s.start(focused: false)
            await timed(f)
            t.expectEqual(f.daemon.effectiveAppliedNits, 210)
            f.daemon.builtInDisplayNits = 75
            f.daemon.appliedNits = 90
            f.daemon.displayNitsChanged()
            s.refresh()
            t.expectEqual(f.daemon.effectiveAppliedNits, 90)
            let rewrites = f.daemon.displayRewrites
            f.daemon.beginHotCornerSleep()
            f.mac.displayAwake = false
            f.daemon.displayPower(4)
            s.screensDidSleep()
            await timed(f, 1)
            s.refresh()
            t.expect(s.musicOnly && f.daemon.nits > 80 && f.daemon.nits <= 90)
            t.expectEqual(f.daemon.panelPower, 4)
            t.expect(!f.daemon.isKeyboardLit && !f.daemon.brightnessZero)
            f.sound.level = 0
            await timed(f, 3)
            t.expectEqual(f.daemon.nits, 0)
            t.expect(s.quietLight == nil)
            f.sound.level = 1
            await timed(f, 1)
            t.expect(f.daemon.nits > 80 && f.daemon.nits <= 90)
            t.expectEqual(f.daemon.displayRewrites, rewrites)
            f.daemon.builtInDisplayNits = 100
            f.daemon.appliedNits = 120
            f.mac.displayAwake = true
            f.daemon.endHotCornerSleep()
            s.wake()
            await timed(f)
            t.expect(!s.musicOnly && f.daemon.nits > 110 && f.daemon.nits <= 120)
            t.expectEqual(s.preferences, p)
            s.finish()
            t.expectEqual(f.daemon.mapping, curve)
        }
    }

    t.test("the temporary ceiling respects native lux bounds and restores the exact curve on exit") {
        let f = Fixture(direct: true, timeDriven: true)
        let native = [[0.0, 0.0], [200, 100], [500, 800]]
        f.daemon.setMapping(native)
        f.daemon.minNits = 50
        f.daemon.maxNits = 300
        f.daemon.builtInDisplayNits = 40
        var p = LightingPreferences()
        p.useDefault = false
        p.limitToMacOS = true
        p.effect = .sound
        p.display.musicBypass = true
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        defer { s.finish() }
        t.expect(f.daemon.mappingWrites.isEmpty) // Follow macOS ignores the saved exception.
        s.preferences.display.rule = .all
        t.expectEqual(f.daemon.mapping?.first?.last, 50)
        f.daemon.builtInDisplayNits = 500
        s.refresh()
        t.expectEqual(f.daemon.mapping?.first?.last, 300)
        f.daemon.builtInDisplayNits = 0
        s.refresh()
        f.daemon.builtInDisplayNits = .nan
        s.refresh()
        f.daemon.builtInDisplayNits = 500
        s.refresh()
        t.expectEqual(f.daemon.mappingWrites.count, 2)
        t.expectEqual(f.daemon.displayRewrites, 2)
        s.preferences.limitToMacOS = false
        t.expectEqual(f.daemon.mapping, LightEmitter.flatMapping)
        s.preferences.limitToMacOS = true
        t.expectEqual(f.daemon.mapping?.first?.last, 300)
        s.preferences.display.musicBypass = false
        t.expectEqual(f.daemon.mapping, native)
        t.expectEqual(f.sound.starts, 1)
        t.expectEqual(f.sound.stops, 0)
        s.preferences.display.musicBypass = true
        s.preferences.effect = .heartbeat
        t.expectEqual(f.daemon.mapping, native)
        s.preferences.effect = .sound
        t.expect(f.daemon.isFlatInEffect)
        s.preferences.useDefault = true
        t.expectEqual(f.daemon.mapping, native)
    }

    t.test("a missing panel reading cannot turn a capped preset into an unlimited one") {
        let f = Fixture(direct: true, timeDriven: true)
        f.daemon.setMapping(LightEmitter.flatMapping)
        f.mappings.mapping = LightEmitter.defaultMapping
        f.daemon.maxNits = 700
        var p = LightingPreferences()
        p.useDefault = false
        p.limitToMacOS = true
        p.effect = .sound
        p.display.rule = .builtIn
        p.display.musicBypass = true
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        t.expectEqual(f.daemon.mapping, LightEmitter.defaultMapping)
        f.daemon.builtInDisplayNits = 140
        s.refresh()
        t.expectEqual(f.daemon.mapping?.first?.last, 150)
        let replacement = [[0.0, 0.0], [140, 88], [600, 900]]
        f.daemon.setMapping(replacement)
        s.refresh()
        t.expectEqual(f.daemon.mapping?.first?.last, 88)
        s.finish()
        t.expectEqual(f.daemon.mapping, replacement)
    }

    for initial in [0.5, 1.0] {
        await t.test("Hot Corner clears an 80% steady fallback with paused capture, from \(initial)") {
            let f = Fixture(direct: true, timeDriven: true)
            f.daemon.setHeld(at: initial, state: 2)
            var p = LightingPreferences()
            p.useDefault = false
            p.effect = .sound
            p.limitToMacOS = true
            p.brightness = 1
            p.music.listening = .automatic
            p.music.idle = .steady
            p.music.idleBrightness = 0.8
            p.display.rule = .all
            p.display.musicBypass = true
            f.sound.capturePaused = true
            // Even a stale last buffer must not keep the music exception open.
            f.sound.activityOverride = true
            let s = LightingSession(controller: f.controller, preferences: p)
            defer { s.finish() }
            s.start(focused: false)
            await timed(f, 4)
            let expected = LogoAnimator.level(forBrightness: 0.8)
            t.expect(s.capturePaused && s.quietLight == .steady)
            t.expect(abs(f.daemon.level - expected) < 0.035 && f.daemon.isHolding)
            t.expectEqual(f.daemon.fadeDuration, 0)
            f.daemon.log.removeAll()
            f.daemon.beginHotCornerSleep()
            f.mac.displayAwake = false
            s.screensDidSleep()
            f.daemon.elapse(0.045)
            f.daemon.displayPower(4)
            await timed(f, 0.75)
            t.expect(f.daemon.level < 0.001, "logo still lit at \(f.daemon.level)")
            await timed(f, 6)
            t.expect(s.musicOnly && s.capturePaused && s.quietLight == nil)
            t.expectEqual(f.daemon.level, 0)
            t.expect(!f.daemon.isKeyboardLit)
            t.expect(!f.daemon.log.contains("DisplayPowerStateEvent=2"))
            t.expect(!f.daemon.log.contains { $0.hasPrefix("mode=") })
            f.mac.displayAwake = true
            f.daemon.endHotCornerSleep()
            s.wake()
            await timed(f, 3)
            t.expectEqual(s.quietLight, .steady)
            t.expect(abs(f.daemon.level - expected) < 0.035)
            t.expectEqual(s.preferences, p)
        }
    }

    t.test("upgrades preserve old profiles, with the display rule initially inactive") {
        var p = LightingPreferences()
        p.brightness = 0.61
        p.closedLid = true
        p.music.source = .treble
        p.music.listening = .always
        let encoded = try JSONEncoder().encode(p)
        let old = try JSONDecoder().decode(LightingPreferences.self, from: encoded)
        t.expectEqual(old.display.rule, .system)
        t.expect(!old.display.musicBypass)
        p.display.rule = .builtIn
        p.display.musicBypass = true
        let copy = try JSONDecoder().decode(LightingPreferences.self, from: JSONEncoder().encode(p))
        t.expectEqual(copy, p)
    }

    t.test("an unknown display state alone cannot darken the logo") {
        var policy = DisplayPolicy()
        policy.rule = .all
        t.expect(!policy.applies(builtInAwake: false, externalAwake: nil))
        t.expect(!policy.applies(builtInAwake: nil, externalAwake: false))
    }

    for rule in [DisplayRule.builtIn, .all] {
        await t.test("a dimmed logo goes dark on sleep and resumes after wake · \(rule)") {
            let f = Fixture(direct: true, timeDriven: true)
            var p = LightingPreferences()
            p.useDefault = false
            p.brightness = 0.48
            p.display.rule = rule
            let s = LightingSession(controller: f.controller, preferences: p)
            defer { s.finish() }
            s.start(focused: false)
            await timed(f, 2)
            let before = f.daemon.level
            t.expect(before > 0.1 && f.daemon.isHolding)
            f.daemon.displayPower(4) // the LED was still held when macOS applied its sleep gate
            s.screensDidSleep() // notification arrives before CG flags change
            f.mac.displayAwake = false
            f.daemon.elapse(1)
            t.expect(s.displayPaused && s.powered && !f.daemon.isKeyboardLit)
            t.expectEqual(f.daemon.level, 0)
            t.expect(!f.daemon.isHolding)
            s.screensChanged()
            s.updatePowerSource()
            s.refresh()
            t.expect(!f.controller.animator!.isAnimating)
            f.mac.displayAwake = true
            f.daemon.displayPower(2)
            s.wake()
            await timed(f, 2)
            t.expect(!s.displayPaused && f.daemon.isKeyboardLit)
            t.expect(abs(f.daemon.level - before) < 0.05)
            t.expectEqual(s.preferences, p)
            t.expect(!f.daemon.log.contains { $0.hasPrefix("mode=") })
        }
    }

    await t.test("an active external display keeps the light on only for All displays off") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.closedLid = true
        p.display.rule = .all
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        f.closeLid()
        s.screensChanged()
        await timed(f, 2)
        t.expect(!s.displayPaused && f.daemon.level > 0.2 && !f.daemon.isKeyboardLit)
        s.preferences.display.rule = .builtIn
        f.daemon.elapse(1)
        t.expect(s.displayPaused && f.daemon.level < 0.01)
        t.expect(!s.mayKeepAwake)
        s.preferences.display.rule = .all
        await timed(f, 2)
        t.expect(!s.displayPaused && f.daemon.level > 0.2)
        f.mac.externalDisplayAwake = false
        f.mac.externalDisplayConnected = true
        s.refresh()
        f.daemon.elapse(1)
        t.expect(s.displayPaused && f.daemon.level < 0.01)
    }

    await t.test("Sound without bypass stops capture, even with Always and a bright fallback") {
        let f = Fixture(direct: true, timeDriven: true)
        f.sound.level = 1
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        p.music.listening = .always
        p.display.rule = .all
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        t.expect(f.sound.isListening)
        f.mac.displayAwake = false
        s.screensDidSleep()
        f.daemon.elapse(1)
        t.expect(!f.sound.isListening && !s.musicOnly && f.daemon.level < 0.01)
        s.preferences.display.musicBypass = true
        await timed(f)
        t.expect(f.sound.isListening && s.musicOnly && f.daemon.level > 0.2)
        s.preferences.display.musicBypass = false
        f.daemon.elapse(1)
        t.expect(!f.sound.isListening && f.daemon.level < 0.01)
    }

    await t.test("music bypass skips idle animation, minimum light and charging but tracks real audio") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.display.rule = .all
        p.display.musicBypass = true
        p.effect = .sound
        p.music.idle = .breathe
        p.minimum = 0.75
        p.charging = true
        f.battery.isCharging = true
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        await timed(f)
        t.expect(s.chargingEffect && s.quietLight == .breathe)
        f.mac.displayAwake = false
        s.screensDidSleep()
        await timed(f, 3)
        t.expect(s.musicOnly && f.sound.isListening)
        t.expect(!s.chargingEffect && s.quietLight == nil && f.daemon.level < 0.01,
                 "charging \(s.chargingEffect), idle \(String(describing: s.quietLight)), level \(f.daemon.level), writes \(f.daemon.log.suffix(12))")
        t.expect(!f.daemon.log.contains("DisplayPowerStateEvent=2"))
        f.sound.level = 1
        await timed(f, 0.7)
        t.expect(f.daemon.level > 0.2 && !f.daemon.isKeyboardLit)
        f.sound.level = 0
        await timed(f, 0.5)
        t.expect(f.daemon.level < 0.01 && s.quietLight == nil && !f.daemon.isKeyboardLit)
        t.expectEqual(f.daemon.log.filter { $0.hasPrefix("DisplayPowerStateEvent=") },
                      ["DisplayPowerStateEvent=2", "DisplayPowerStateEvent=4"])
        f.sound.level = 1
        await timed(f)
        t.expect(f.daemon.level > 0.2)
        s.setFocus(true)
        f.daemon.elapse(1)
        t.expect(!f.sound.isListening && f.daemon.level < 0.01 && s.displayPaused)
        s.setFocus(false)
        await timed(f)
        t.expect(f.sound.isListening && f.daemon.level > 0.2)
        f.sound.level = 0
        f.battery.isCharging = false
        f.mac.displayAwake = true
        f.daemon.displayPower(2)
        s.wake()
        await timed(f, 2)
        t.expect(!s.musicOnly && !s.displayPaused && f.daemon.isKeyboardLit)
        t.expectEqual(s.quietLight, .breathe)
        t.expect(!f.daemon.log.contains { $0.hasPrefix("mode=") })
        t.expectEqual(s.preferences, p)
    }

    await t.test("music bypass cannot enable another mode, open a closed lid, or undo manual off") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .pulse
        p.display.rule = .builtIn
        p.display.musicBypass = true
        f.sound.level = 1
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        f.closeLid()
        s.screensChanged()
        f.daemon.elapse(1)
        t.expect(s.displayPaused && !f.sound.isListening && f.daemon.level < 0.01)
        s.preferences.effect = .sound
        t.expect(s.displayPaused && !f.sound.isListening)
        s.preferences.closedLid = true
        await timed(f)
        t.expect(s.musicOnly && f.sound.isListening && f.daemon.level > 0.2)
        t.expect(!f.daemon.log.contains("DisplayPowerStateEvent=2"))
        t.expect(s.setPower(false))
        await s.waitForPower()
        f.openLid()
        s.wake()
        t.expect(!s.powered && !f.sound.isListening && f.daemon.mode == 0)
    }

    await t.test("full Mac sleep overrides music, even after a screen configuration event") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        p.display.rule = .all
        p.display.musicBypass = true
        f.sound.level = 1
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        f.mac.displayAwake = false
        s.screensDidSleep()
        await timed(f)
        s.sleep()
        s.screensChanged()
        s.refresh()
        f.daemon.elapse(1)
        t.expect(!f.sound.isListening && !f.daemon.isKeyboardLit && f.daemon.level < 0.01)
        f.mac.displayAwake = true
        f.daemon.displayPower(2)
        s.wake()
        await timed(f)
        t.expect(f.sound.isListening && f.daemon.level > 0.2)
    }

    await t.test("a real wake during bypass never sends a late sleep event") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.display.rule = .all
        p.display.musicBypass = true
        p.effect = .sound
        f.sound.level = 1
        let s = LightingSession(controller: f.controller, preferences: p)
        defer { s.finish() }
        s.start(focused: false)
        await timed(f)
        f.mac.displayAwake = false
        f.daemon.displayPower(4)
        s.screensDidSleep()
        await timed(f, 0.7)
        t.expect(f.daemon.level > 0.2)
        t.expectEqual(f.daemon.panelPower, 4)
        t.expectEqual(f.daemon.keyboardPower, 4)
        t.expectEqual(f.daemon.logoPower, 2)
        t.expect(!f.daemon.isKeyboardLit)
        let startOfWake = f.daemon.log.endIndex
        f.mac.displayAwake = true
        f.daemon.displayPower(2)
        s.wakeStarted()
        f.sound.level = 0
        await timed(f, 0.35)
        s.wake()
        await timed(f, 2)
        t.expectEqual(f.daemon.panelPower, 2)
        t.expectEqual(f.daemon.keyboardPower, 2)
        t.expectEqual(f.daemon.logoPower, 2)
        t.expect(!f.daemon.log[startOfWake...].contains("DisplayPowerStateEvent=4"))
        t.expectEqual(s.quietLight, .steady)
    }

    t.test("a display-off rule can suppress Default without changing the global power preference") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.display.rule = .all
        p.display.musicBypass = true
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        f.mac.displayAwake = false
        s.screensDidSleep()
        f.daemon.elapse(1)
        t.expect(s.displayPaused && !f.sound.isListening && f.daemon.level < 0.01)
        f.mac.displayAwake = true
        f.daemon.displayPower(2)
        s.wake()
        f.daemon.elapse(1)
        t.expect(f.daemon.lit && !s.displayPaused)
        t.expect(f.daemon.mappingWrites.isEmpty)
        t.expect(!f.daemon.log.contains { $0.hasPrefix("mode=") })
        s.finish()
    }

    t.test("Morse loops stop when the display sleeps and never restart on wake") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.display.rule = .builtIn
        p.useDefault = false
        p.effect = .morse
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        s.toggleMorse("SOS", loops: true)
        t.expect(s.sendingMorse)
        s.screensDidSleep()
        s.toggleMorse("SOS", loops: true)
        t.expect(!s.sendingMorse && f.controller.morse == nil)
        s.wake()
        t.expectEqual(f.controller.effect, .morse)
        t.expect(!s.sendingMorse && !f.controller.animator!.isPlaying)
        s.finish()
    }
}
