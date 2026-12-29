import Foundation
import LidBloomCore

@MainActor
func captureTests(_ t: TestHarness) async {
    print("\nSystem audio capture lifecycle")

    t.test("a new playback stream gets its first buffer even at the Auto timeout") {
        for start in [4.98, 5.0, 5.02] {
            var gate = CaptureGate()
            t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [80], audible: false), .open)
            t.expectEqual(gate.update(at: start, mode: .automatic, outputs: [80, 81], audible: false), .none)
            t.expectEqual(gate.update(at: start + 0.03, mode: .automatic, outputs: [81], audible: false), .none)
            t.expectEqual(gate.update(at: start + 0.06, mode: .automatic, outputs: [81], audible: true), .none)
            t.expectEqual(gate.update(at: start + 5.04, mode: .automatic, outputs: [81], audible: false), .none)
            t.expectEqual(gate.update(at: start + 5.08, mode: .automatic, outputs: [81], audible: false), .close)
        }
    }

    t.test("an output replacement at timeout that stays silent receives only one grace period") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [1], audible: false), .open)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [2], audible: false), .none)
        t.expectEqual(gate.update(at: 10, mode: .automatic, outputs: [2], audible: false), .close)
        t.expectEqual(gate.update(at: 12, mode: .automatic, outputs: [2], audible: false), .none)
    }

    t.test("Auto closes on the first quiet tick after the last output stops") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [], audible: false), .none)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [42], audible: false), .open)
        t.expectEqual(gate.update(at: 6, mode: .automatic, outputs: [42], audible: true), .none)
        t.expectEqual(gate.update(at: 6.03, mode: .automatic, outputs: [], audible: true), .none)
        t.expectEqual(gate.update(at: 6.09, mode: .automatic, outputs: [], audible: false), .close)
        t.expectEqual(gate.update(at: 9, mode: .automatic, outputs: [], audible: false), .none)
        t.expectEqual(gate.update(at: 10, mode: .automatic, outputs: [42], audible: false), .open)
    }

    t.test("a stop and restart between ticks wakes a paused tap exactly once") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [42], audible: false), .open)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [42], audible: false), .close)
        gate.outputStopped(42)
        t.expectEqual(gate.update(at: 5.03, mode: .automatic, outputs: [42], audible: false), .open)
        t.expectEqual(gate.update(at: 5.06, mode: .automatic, outputs: [42], audible: false), .none)
        t.expectEqual(gate.update(at: 10.04, mode: .automatic, outputs: [42], audible: false), .close)
        t.expectEqual(gate.update(at: 10.07, mode: .automatic, outputs: [42], audible: false), .none)
    }

    t.test("a same-process restart at the deadline keeps the existing tap open") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [1, 2], audible: true), .open)
        gate.outputStopped(1)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [1, 2], audible: false), .none)
        t.expectEqual(gate.update(at: 9.99, mode: .automatic, outputs: [1], audible: false), .none)
        t.expectEqual(gate.update(at: 10, mode: .automatic, outputs: [1], audible: false), .close)
    }

    t.test("a stopped output cannot wake a different silent stream") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [1, 2], audible: false), .open)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [1, 2], audible: false), .close)
        gate.outputStopped(1)
        gate.outputStopped(1)
        t.expectEqual(gate.update(at: 5.03, mode: .automatic, outputs: [2], audible: false), .none)
        gate.outputStopped(2)
        t.expectEqual(gate.update(at: 5.06, mode: .automatic, outputs: [], audible: false), .none)
    }

    t.test("a quiet passage on a running output gets five seconds from the last sound") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [1], audible: true), .open)
        t.expectEqual(gate.update(at: 4.97, mode: .automatic, outputs: [1], audible: false), .none)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [1], audible: true), .none)
        t.expectEqual(gate.update(at: 9.99, mode: .automatic, outputs: [1], audible: false), .none)
        t.expectEqual(gate.update(at: 10, mode: .automatic, outputs: [1], audible: false), .close)
    }

    t.test("manual resume with no reported output waits for a first buffer but does not poll") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [], audible: false, retry: true), .open)
        t.expectEqual(gate.update(at: 0.03, mode: .automatic, outputs: [], audible: false), .none)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [], audible: false), .close)
        t.expectEqual(gate.update(at: 10, mode: .automatic, outputs: [], audible: false), .none)
        t.expectEqual(gate.update(at: 11, mode: .automatic, outputs: [], audible: false, retry: true), .open)
        t.expectEqual(gate.update(at: 11.03, mode: .automatic, outputs: [3], audible: false), .none)
        t.expectEqual(gate.update(at: 11.06, mode: .automatic, outputs: [], audible: false), .close)
    }

    t.test("an open but silent client cannot cycle the recording indicator") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [1], audible: false), .open)
        t.expectEqual(gate.update(at: 5, mode: .automatic, outputs: [1], audible: false), .close)
        for i in 6...3600 {
            t.expectEqual(gate.update(at: Double(i), mode: .automatic, outputs: [1], audible: false), .none)
        }
        t.expectEqual(gate.update(at: 3601, mode: .automatic, outputs: [1, 2], audible: false), .open)
        t.expectEqual(gate.update(at: 3606, mode: .automatic, outputs: [1], audible: false), .close)
        t.expectEqual(gate.update(at: 3607, mode: .automatic, outputs: [1], audible: false, retry: true), .open)
    }

    t.test("Always starts right away, plays through silence, and respects live mode changes") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .always, outputs: [], audible: false), .open)
        t.expectEqual(gate.update(at: 90, mode: .always, outputs: [], audible: false), .none)
        t.expectEqual(gate.update(at: 91, mode: .automatic, outputs: [], audible: false), .close)
        t.expectEqual(gate.update(at: 92, mode: .always, outputs: [], audible: false), .open)
        t.expectEqual(gate.update(at: 95, mode: .automatic, outputs: [10], audible: true), .none)
        t.expectEqual(gate.update(at: 96, mode: .automatic, outputs: [10], audible: false), .none)
        t.expectEqual(gate.update(at: 100, mode: .automatic, outputs: [10], audible: false), .close)
    }

    t.test("changing route does not open a tap in silence with no output") {
        var gate = CaptureGate()
        t.expectEqual(gate.update(at: 0, mode: .automatic, outputs: [], audible: false, deviceChanged: true), .none)
        t.expectEqual(gate.update(at: 1, mode: .automatic, outputs: [2], audible: true), .open)
        t.expectEqual(gate.update(at: 3, mode: .automatic, outputs: [2], audible: true, deviceChanged: true), .reconnect)
        t.expectEqual(gate.update(at: 4, mode: .automatic, outputs: [], audible: false, deviceChanged: true), .close)
        t.expectEqual(gate.update(at: 5, mode: .always, outputs: [], audible: false), .open)
        t.expectEqual(gate.update(at: 6, mode: .always, outputs: [], audible: false, deviceChanged: true), .reconnect)
    }

    t.test("1.5.0 profiles retain their entire preset and gain Auto mode") {
        var original = LightingPreferences()
        original.useDefault = false
        original.menuIcon = true
        original.closedLid = true
        original.effect = .sound
        original.music.source = .treble
        original.music.idle = .pulse
        original.music.idleDelay = 7.5
        original.music.maxFall = 4
        let data = try JSONEncoder().encode(original)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var music = object["music"] as! [String: Any]
        music.removeValue(forKey: "listening")
        object["music"] = music
        let legacy = try JSONSerialization.data(withJSONObject: object)
        var decoded = try JSONDecoder().decode(LightingPreferences.self, from: legacy)
        t.expectEqual(decoded, original)
        t.expectEqual(decoded.music.listening, .automatic)
        decoded.music.listening = .always
        let saved = try JSONEncoder().encode(decoded)
        let restored = try JSONDecoder().decode(LightingPreferences.self, from: saved)
        t.expectEqual(restored.music.listening, .always)
    }

    await t.test("a paused tap leaves the quiet effect active, and a manual retry returns to Sound") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        p.music.idle = .breathe
        f.sound.capturePaused = true
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        defer { s.finish() }
        for _ in 0..<100 { await Task.yield() }
        t.expect(s.capturePaused)
        t.expectEqual(s.quietLight, .breathe)
        s.retryCapture()
        f.sound.level = 0.8
        for _ in 0..<100 { await Task.yield() }
        t.expect(!s.capturePaused)
        t.expectEqual(s.quietLight, nil)
        t.expectEqual(f.sound.retryCount, 1)
        s.preferences.music.listening = .always
        t.expectEqual(f.sound.listening, .always)
        s.setFocus(true)
        t.expect(!s.capturePaused && !f.sound.isListening)
        s.retryCapture()
        t.expectEqual(f.sound.retryCount, 1)
    }

    await t.test("an audio permission error after waiting releases the source and shows the failure") {
        let f = Fixture(direct: true, timeDriven: true)
        var p = LightingPreferences()
        p.useDefault = false
        p.effect = .sound
        f.sound.capturePaused = true
        let s = LightingSession(controller: f.controller, preferences: p)
        s.start(focused: false)
        defer { s.finish() }
        for _ in 0..<100 { await Task.yield() }
        f.sound.captureError = .cannotListen(status: 1)
        for _ in 0..<200 { await Task.yield() }
        t.expect(!f.sound.isListening && !s.capturePaused)
        t.expectEqual(s.quietLight, nil)
        t.expect(s.error != nil)
        t.expectEqual(s.preferences.effect, .none)
    }
}
