import LidBloomCore
import SwiftUI

extension LightingSession {
    var lightingTitle: String {
        let p = preferences
        if !available { return "Unavailable" }
        if focused { return "Paused by Focus" }
        if !powered { return "Light off" }
        if displayPaused { return "Display off" }
        if musicOnly { return "Music only" }
        if p.useDefault { return "Default" }
        if sendingMorse { return "Morse code" }
        if chargingEffect { return "Charging · Breathe" }
        if let idle = quietLight { return "Idle · " + idle.rawValue }
        if capturePaused { return "Sound · Idle" }
        if p.effect == .sound { return "Sound · " + p.music.source.rawValue }
        return p.effect.title
    }
}

struct LidView: View {
    let session: LightingSession
    let silver: Bool
    @State private var glow = 0.0
    @State private var history = Array(repeating: 0.0, count: 33)
    @State private var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var caption: String {
        let p = session.preferences
        let saved = p.useDefault ? "Default" : p.effect.title
        if !session.available { return "Check hardware support" }
        if session.focused { return "After Focus · " + (session.powered ? saved : "Off") }
        if !session.powered { return "Saved · " + saved }
        if session.displayPaused { return "On wake · " + saved }
        if session.musicOnly { return session.capturePaused ? "Waiting for audio" : "Sound · " + p.music.source.rawValue }
        if p.useDefault { return "Managed by macOS" }
        if session.sendingMorse { return p.limitToMacOS ? "macOS brightness" : "Full brightness" }
        if session.chargingEffect { return "Until charging ends" }
        if session.capturePaused { return "Audio capture paused" }
        if session.quietLight != nil { return "Listening for audio" }
        if p.battery { return "Follows battery" }
        let percent = p.brightness.formatted(.percent.precision(.fractionLength(0)))
        if p.limitToMacOS && p.effect != .morse { return percent + " of macOS" }
        if p.effect == .morse { return "Ready · " + percent + " idle" }
        if let cycle = p.cycle { return percent + " peak · " + String(format: "%.1f s", cycle) }
        return percent + (p.effect == .sound ? " peak" : " brightness")
    }

    private var sound: Bool {
        session.customActive && session.preferences.effect == .sound && !session.sendingMorse
            && !session.chargingEffect && session.quietLight == nil && !session.capturePaused
    }

    var body: some View {
        VStack(spacing: 22) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: silver ? [Color(white: 0.92), Color(white: 0.69)] :
                        [Color(white: 0.36), Color(white: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.25), lineWidth: 0.8)
                    Image(systemName: "apple.logo")
                        .font(.system(size: 32))
                        .foregroundStyle(.black.opacity(0.45))
                        .overlay {
                            Image(systemName: "apple.logo").font(.system(size: 32))
                                .foregroundStyle(.white).shadow(color: .white.opacity(0.8), radius: 7)
                                .opacity(glow)
                        }
                }
                .frame(width: 178, height: 125)
                .rotation3DEffect(.degrees(8), axis: (1, 0, 0), perspective: 0.28)
                .shadow(color: .black.opacity(0.2), radius: 7, y: 6)
                .accessibilityHidden(true)
            if sound && !reduceMotion {
                HStack(spacing: 2) {
                    ForEach(history.indices, id: \.self) { index in
                        Capsule().fill(Color.accentColor.opacity(0.22 + 0.78 * history[index]))
                            .frame(width: 2, height: 2 + 24 * history[index])
                    }
                }.frame(height: 26).accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                Text(session.lightingTitle).font(.system(size: 16, weight: .semibold))
                Text(caption).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            if let win = note.object as? NSWindow, win.title == "Lid Bloom" { visible = win.occlusionState.contains(.visible) }
        }
        .task(id: visible) {
            guard visible else { return }
            var frame = 0
            while !Task.isCancelled {
                let next = session.lit && !session.displayPaused ? session.controller.liveGlow : 0
                glow = reduceMotion && session.customActive && !session.displayPaused && !session.musicOnly && session.preferences.effect != .none
                    ? session.preferences.brightness : next
                if sound && frame.isMultiple(of: 2) {
                    history.removeFirst()
                    history.append(glow)
                }
                frame += 1
                do { try await Task.sleep(for: .milliseconds(session.customActive ? 33 : 200)) }
                catch { return }
            }
        }
    }
}
