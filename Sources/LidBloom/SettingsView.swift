import AppKit
import SwiftUI
import LidBloomCore

private enum SectionTab: String, CaseIterable {
    case light = "Light", rules = "Rules", automation = "Automation", general = "General"
    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .rules: "line.3.horizontal.decrease"
        case .automation: "bolt"
        case .general: "gearshape"
        }
    }
}

private extension LogoEffect {
    var symbol: String {
        switch self {
        case .none: "circle"
        case .breathe: "wind"
        case .pulse: "waveform.path.ecg"
        case .heartbeat: "heart"
        case .morse: "dot.radiowaves.left.and.right"
        case .sound: "waveform"
        }
    }
}

private extension LightingPreferences {
    var brightnessTitle: String {
        switch effect {
        case .none: "Brightness"
        case .morse: "Idle brightness"
        default: "Peak brightness"
        }
    }

    func levelLabel(_ level: Double) -> String {
        level.formatted(.percent.precision(.fractionLength(0))) + (limitToMacOS ? " of macOS" : "")
    }
}

/// Let the segmented control fill its row, including the quick menu, where
/// SwiftUI otherwise keeps the control at the width of its labels.
private struct Segments<Value: Hashable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]

    @MainActor final class Coordinator: NSObject {
        var owner: Segments
        init(_ owner: Segments) { self.owner = owner }
        @objc func select(_ sender: NSSegmentedControl) {
            guard owner.options.indices.contains(sender.selectedSegment) else { return }
            owner.selection = owner.options[sender.selectedSegment].0
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let view = NSSegmentedControl(labels: options.map { $0.1 }, trackingMode: .selectOne,
                                     target: context.coordinator, action: #selector(Coordinator.select(_:)))
        view.setAccessibilityLabel(title)
        view.segmentDistribution = .fillEqually
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: NSSegmentedControl, context: Context) {
        context.coordinator.owner = self
        view.isEnabled = context.environment.isEnabled
        view.selectedSegment = options.firstIndex { $0.0 == selection } ?? -1
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.intrinsicContentSize.height)
    }
}

private struct ModePicker: View {
    @Bindable var session: LightingSession

    var body: some View {
        Segments(title: "Mode", selection: $session.preferences.useDefault,
                 options: [(true, "Default"), (false, "Custom")])
            .disabled(!session.available)
    }
}

private struct PowerSwitch: View {
    let session: LightingSession
    var summary: String?

    var body: some View {
        Toggle(isOn: Binding(get: { session.powered }, set: { session.setPower($0) })) {
            if let summary {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lid Bloom").font(.headline)
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Logo light")
            }
        }
        .toggleStyle(.switch)
        .disabled(session.focused || session.switching || !session.available)
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct QuickControls: View {
    @Bindable var session: LightingSession
    private var p: LightingPreferences { session.preferences }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PowerSwitch(session: session, summary: session.lightingTitle)
            ModePicker(session: session)
            if p.useDefault {
                Note("Brightness follows your display.")
            } else if p.battery {
                Note(session.batteryLabel)
            } else {
                ValueSlider(title: p.brightnessTitle, value: $session.preferences.brightness, range: 0.01...1,
                            relativeToMacOS: p.limitToMacOS)
                    .disabled(!session.available)
            }
            if session.capturePaused {
                Button("Resume audio capture", systemImage: "play.fill") { session.retryCapture() }
                    .buttonStyle(.borderless)
            }
            Divider()
            HStack {
                Button("Settings…", systemImage: "gearshape") { AppDelegate.shared.showSettings() }.keyboardShortcut(",")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }.buttonStyle(.borderless)
        }
        .padding(16).frame(width: 268)
        .environment(\.appearsActive, true)
    }
}

private extension LightingSession {
    var batteryLabel: String {
        customActive ? "Battery · " + preferences.levelLabel(activeBrightness) : "Brightness follows battery level."
    }
}

private enum SoundPage { case quiet, motion }

struct SettingsView: View {
    static let size = NSSize(width: 738, height: 590)
    @Bindable var session: LightingSession
    @State private var page = SectionTab.light
    @State private var soundPage: SoundPage?
    @State private var login = LaunchAtLogin.isEnabled
    @Environment(\.appearsActive) private var active
    @State private var morseText = "SOS"
    @State private var loop = false
    private let silver = MacFinish.current() == .silver
    private var p: LightingPreferences { session.preferences }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Lid Bloom").font(.system(size: 16, weight: .semibold))
                    .padding(.leading, 76)
                Spacer()
                ForEach(SectionTab.allCases, id: \.self) { item in
                    Button {
                        soundPage = nil
                        page = item
                    } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .padding(.horizontal, 13).frame(height: 32)
                            .background { if page == item { selectedTab } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16).frame(height: 60)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 16) {
                    LidView(session: session, silver: silver)
                    if page == .light && session.capturePaused {
                        Button("Resume audio", systemImage: "play.fill") { session.retryCapture() }
                            .controlSize(.small)
                            .help("Start listening again if your player has kept a silent stream open.")
                    }
                    if page != .automation {
                        PowerSwitch(session: session)
                        ModePicker(session: session).frame(width: 166)
                    }
                }
                .frame(width: 230).frame(maxHeight: .infinity)
                .background(LinearGradient(colors: [.primary.opacity(0.015), .blue.opacity(0.055)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                Divider()
                Group {
                    switch page {
                    case .light: light
                    case .rules: rules
                    case .automation: guide
                    case .general: general
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .background(.regularMaterial)
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: p.useDefault) { _, _ in soundPage = nil }
        .onChange(of: p.effect) { _, _ in soundPage = nil }
        .ignoresSafeArea()
        .alert("Lid Bloom", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("OK", role: .cancel) { session.error = nil }
        } message: { Text(session.error ?? "") }
    }

    @ViewBuilder private var selectedTab: some View {
        if #available(macOS 26, *) {
            Capsule().fill(.primary.opacity(0.04)).glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(.primary.opacity(0.095))
        }
    }

    @ViewBuilder private var light: some View {
        if !session.available {
            ContentUnavailableView("Logo unavailable", systemImage: "lightbulb.slash",
                                   description: Text("This build needs a PROLED XDR MacBook Pro with direct CoreBrightness access."))
        } else if p.useDefault {
            GroupPanel {
                DetailRow(icon: "sun.max", title: "Automatic brightness", detail: "Follows the display and ambient light.")
                Divider()
                DetailRow(icon: "slider.horizontal.3", title: "Saved Custom preset", detail: preset)
            }
        } else if let soundPage, p.effect == .sound {
            VStack(alignment: .leading, spacing: 14) {
                Button("Sound", systemImage: "chevron.left") { self.soundPage = nil }
                    .buttonStyle(.borderless)
                switch soundPage {
                case .quiet: quiet
                case .motion: motion
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                brightness
                GroupPanel {
                    effectPicker
                    Divider()
                    tuning
                }
                if p.effect == .sound {
                    GroupPanel {
                        link("When silent", "speaker.slash", idleSummary, .quiet)
                        Divider()
                        link("Listening & motion", "slider.horizontal.3", p.music.listening.rawValue, .motion)
                    }
                }
                if session.focused {
                    Note("Changes apply when Focus ends.")
                } else if p.charging && p.effect == .sound {
                    Note("While charging, Breathe replaces the silent fallback.")
                } else if p.charging && p.effect != .breathe {
                    Note(p.effect == .morse ? "While charging, Breathe runs between messages." :
                         "While charging, Breathe replaces this effect.")
                }
            }
        }
    }

    private var brightness: some View {
        GroupPanel {
            HStack {
                Text(p.brightnessTitle).fontWeight(.medium)
                Spacer()
                Picker("Set brightness by", selection: $session.preferences.battery) {
                    Text("Manual").tag(false)
                    Text("Battery").tag(true)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 145)
            }
            if p.battery {
                Label(session.batteryLabel, systemImage: "battery.75percent").foregroundStyle(Color.accentColor)
            } else {
                ValueSlider(title: p.brightnessTitle, value: $session.preferences.brightness,
                            range: 0.01...1, suns: true, relativeToMacOS: p.limitToMacOS)
            }
            Divider()
            Toggle(isOn: $session.preferences.limitToMacOS) {
                HStack { Text("Limit to macOS brightness"); Spacer() }
            }.toggleStyle(.switch).controlSize(.small)
                .help("At 100%, peaks follow display brightness and ambient light. Lower values dim the logo further.")
        }
    }

    private func link(_ title: String, _ symbol: String, _ detail: String, _ destination: SoundPage) -> some View {
        Button {
            soundPage = destination
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(detail).font(.callout).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).font(.caption.bold())
            }.frame(minHeight: 20).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var idleSummary: String {
        guard p.music.idle != .dark else { return "Dark" }
        return p.music.idle.rawValue + " · " + p.music.idleBrightness.formatted(.percent.precision(.fractionLength(0))) + " of peak"
    }

    private var preset: String {
        let level = p.battery ? "Battery" : p.levelLabel(p.brightness)
        if p.effect == .morse { return "Morse · " + level + " idle" }
        return p.effect.title + (p.effect == .sound ? " · " + p.music.source.rawValue : "") + " · " + level
    }

    private var effectPicker: some View {
        HStack(spacing: 2) {
            ForEach(LogoEffect.allCases, id: \.self) { effect in
                let selected = session.preferences.effect == effect
                Button {
                    session.preferences.effect = effect
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: effect.symbol).font(.system(size: 15)).frame(height: 18)
                        Text(effect.title).font(.system(size: 11, weight: selected ? .medium : .regular))
                            .lineLimit(1).minimumScaleFactor(0.9)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(selected ? Color.accentColor : .primary)
                    .background(Color.accentColor.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(effect == .sound && !session.controller.canFollowSound)
            }
        }
    }

    @ViewBuilder private var tuning: some View {
        switch p.effect {
        case .none:
            ValueSlider(title: "Switch fade", value: $session.preferences.fade, range: 0...3, unit: .seconds)
        case .breathe, .pulse, .heartbeat:
            HStack(spacing: 18) {
                cycle(p.effect)
                ValueSlider(title: "Minimum", value: $session.preferences.minimum, range: 0...0.9, unit: .ofPeak)
            }
        case .morse:
            morseControls
        case .sound:
            VStack(alignment: .leading, spacing: 7) {
                Text("Respond to")
                Segments(title: "Respond to", selection: $session.preferences.music.source,
                         options: MusicSource.allCases.map { ($0, $0.rawValue) })
                Note(p.music.source.detail)
            }
            Divider()
            HStack(spacing: 18) {
                ValueSlider(title: "Sensitivity", value: $session.preferences.music.sensitivity, range: 0...1)
                ValueSlider(title: "Fade out", value: $session.preferences.music.fadeOut,
                            range: 0.08...1, unit: .milliseconds)
            }
        }
    }

    @ViewBuilder private func cycle(_ effect: LogoEffect) -> some View {
        switch effect {
        case .breathe:
            ValueSlider(title: "Cycle length", value: $session.preferences.breathe, range: 2...12, unit: .seconds)
        case .pulse:
            ValueSlider(title: "Cycle length", value: $session.preferences.pulse, range: 0.7...5, unit: .seconds)
        case .heartbeat:
            ValueSlider(title: "Cycle length", value: $session.preferences.heartbeat, range: 1...3, unit: .seconds)
        default: EmptyView()
        }
    }

    private var morseControls: some View {
        let valid = MorseCode.canSend(morseText)
        let canPlay = session.customActive && !session.displayPaused && !session.switching && valid
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Morse code").fontWeight(.medium)
                Spacer()
                Text("\(morseText.count)/\(MorseCode.maxLength)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            TextField("Type a message", text: $morseText)
                .textFieldStyle(.roundedBorder)
                .disabled(session.sendingMorse)
                .onChange(of: morseText) { _, text in
                    if text.count > MorseCode.maxLength { morseText = String(text.prefix(MorseCode.maxLength)) }
                }
                .onSubmit {
                    if canPlay && !session.sendingMorse { session.toggleMorse(morseText, loops: loop) }
                }
            let code = MorseCode.notation(morseText)
            Text(valid ? code : "Enter letters, digits or punctuation.")
                .font(valid ? .system(size: 14, weight: .medium, design: .monospaced) : .callout)
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .help(code)
            HStack(spacing: 12) {
                Button {
                    session.toggleMorse(morseText, loops: loop)
                } label: {
                    Label(session.sendingMorse ? "Stop" : "Play", systemImage: session.sendingMorse ? "stop.fill" : "play.fill")
                        .frame(minWidth: 58)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!session.sendingMorse && !canPlay)
                Toggle("Loop", isOn: $loop)
                    .toggleStyle(.checkbox)
                    .onChange(of: loop) { _, value in session.controller.setMorseLoops(value) }
                Spacer()
                Text(session.preferences.limitToMacOS ? "Flashes at macOS brightness" : "Flashes at full brightness")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var quiet: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupPanel {
                HStack {
                    Text("When silent").fontWeight(.medium)
                    Spacer()
                    Picker("When silent", selection: $session.preferences.music.idle) {
                        ForEach(QuietLight.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.labelsHidden().frame(width: 150)
                }
                if p.music.idle != .dark {
                    Divider()
                    ValueSlider(title: "Brightness", value: $session.preferences.music.idleBrightness,
                                range: 0.01...1, unit: .ofPeak)
                    if !p.battery || session.customActive {
                        let peak = p.battery ? session.activeBrightness : p.brightness
                        Note("Current idle level is " + p.levelLabel(peak * p.music.idleBrightness) + ".")
                    }
                    if p.music.idle != .steady {
                        Divider()
                        cycle(p.music.idle.effect)
                    }
                    Divider()
                    ValueSlider(title: "Wait after playback", value: $session.preferences.music.idleDelay,
                                range: 0.2...8, unit: .seconds)
                }
            }
            if p.display.rule != .system {
                Label("While the display rule applies, silence keeps the logo dark.", systemImage: "moon")
                    .font(.callout).foregroundStyle(Color.accentColor)
            }
            if p.charging { Note("While charging, Breathe replaces the silent fallback.") }
        }
    }

    private var motion: some View {
        VStack(alignment: .leading, spacing: 13) {
            GroupPanel {
                HStack {
                    Text("Listening").fontWeight(.medium)
                    Spacer()
                    Picker("Listening", selection: $session.preferences.music.listening) {
                        ForEach(ListeningMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 164)
                }
                Note(p.music.listening == .automatic
                     ? "Capture pauses when output stops or after five seconds of silence on an open stream. If playback resumes undetected, use Resume audio."
                     : "Capture stays active in silence. macOS may show the purple recording indicator throughout.")
            }
            GroupPanel {
                ValueSlider(title: "Minimum while playing", value: $session.preferences.soundMinimum,
                            range: 0...0.9, unit: .ofPeak)
                Divider()
                HStack(spacing: 20) {
                    RateLimit(title: "Max rise", rate: $session.preferences.music.maxRise)
                    RateLimit(title: "Max fall", rate: $session.preferences.music.maxFall)
                }
                Note("Rise and fall limit how fast each pulse moves. At 100%/s the light can cover its full range in one second. Fade out sets how long a sound lingers.")
            }
        }
    }

    private var sleepDetail: String {
        if !p.display.musicBypass { return "The logo stays dark until the display wakes." }
        if p.useDefault || p.effect != .sound {
            return "The logo stays dark in this mode. Music only applies when you select Custom → Sound."
        }
        let limit = p.limitToMacOS ? " The brightness limit holds at its last value before sleep." : ""
        return "Sound reacts to audio and stays dark in silence." + limit
    }

    private var lidDetail: String {
        if !session.controller.canLightWithLidClosed { return "Closed-lid lighting is unavailable on this Mac." }
        if !p.lidRuleAllowsLighting { return "The built-in display rule keeps the logo off in this mode." }
        return (p.display.rule == .builtIn ? "Only music can light the logo. " : "") + "May keep your Mac awake while plugged in."
    }

    private var rules: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Display sleep", systemImage: "display").font(.headline)
            GroupPanel {
                HStack {
                    Text("Apply when")
                    Spacer()
                    Picker("Apply when", selection: $session.preferences.display.rule) {
                        Text("macOS decides").tag(DisplayRule.system)
                        Text("All displays sleep").tag(DisplayRule.all)
                        Text("Built-in display sleeps").tag(DisplayRule.builtIn)
                    }.labelsHidden().frame(width: 204)
                }
                if p.display.rule == .system {
                    Note("macOS controls the logo during display sleep.")
                } else {
                    Divider()
                    HStack {
                        Text("Logo")
                        Spacer()
                        Picker("Logo during display sleep", selection: $session.preferences.display.musicBypass) {
                            Text("Off").tag(false)
                            Text("Music only").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 182)
                    }
                    Note(sleepDetail)
                }
            }
            Label("Custom lighting", systemImage: "laptopcomputer").font(.headline).padding(.top, 4)
            GroupPanel {
                Toggle(isOn: $session.preferences.closedLid) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Allow light with lid closed")
                        Note(lidDetail)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.disabled(!session.controller.canLightWithLidClosed || !p.lidRuleAllowsLighting)
                Divider()
                Toggle(isOn: $session.preferences.charging) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Breathe while charging")
                        Note("Music in Sound mode and active Morse messages take priority over Breathe.")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.toggleStyle(.switch)
            Note("Power off, a Focus pause and Mac sleep always keep the logo dark.")
        }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 17) {
            Label("Focus Filters", systemImage: "moon").font(.headline)
            Text("Keep the logo dark during a Focus. When it ends, your saved lighting returns. If the light was already off, it stays off.")
            Text("In System Settings › Focus, choose a Focus, then select Add Filter › Lid Bloom and enable Pause Lid Bloom.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            Label("Shortcuts", systemImage: "square.2.layers.3d").font(.headline)
            Text("Set the power, mode or brightness automatically. For example, switch to Custom at sunset.")
            Text("In Shortcuts, create a shortcut and search for Lid Bloom to find its actions.")
                .font(.callout).foregroundStyle(.secondary)
        }.lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 11) {
            GroupPanel {
                Toggle(isOn: $session.preferences.menuIcon) { HStack { Text("Show menu bar icon"); Spacer() } }
                Divider()
                Toggle(isOn: Binding(get: { login }, set: { value in
                    do { try LaunchAtLogin.setEnabled(value) } catch { session.error = error.localizedDescription }
                    login = LaunchAtLogin.isEnabled
                })) { HStack { Text("Launch at login"); Spacer() } }.disabled(AppDelegate.simulated)
            }
            Text("Open Lid Bloom from Spotlight to return to Settings.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("Lid Bloom " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "· Preview")).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Quit Lid Bloom") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .toggleStyle(.switch)
        .onAppear { login = LaunchAtLogin.isEnabled }
        .onChange(of: active) { _, isActive in
            if isActive { login = LaunchAtLogin.isEnabled }
        }
    }
}

private struct DetailRow: View {
    let icon: String, title: String, detail: String
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            Image(systemName: icon).foregroundStyle(.secondary).font(.title3)
        }
    }
}

private struct GroupPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.09), lineWidth: 0.8))
    }
}

private struct ValueSlider: View {
    enum Unit { case percent, ofPeak, seconds, milliseconds }
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit: Unit = .percent
    var suns = false
    var relativeToMacOS = false
    private var label: String {
        switch unit {
        case .percent, .ofPeak:
            let percent = value.formatted(.percent.precision(.fractionLength(0)))
            return percent + (unit == .ofPeak ? " of peak" : relativeToMacOS ? " of macOS" : "")
        case .seconds: return String(format: "%.1f s", value)
        case .milliseconds: return "\(Int((value * 1000).rounded())) ms"
        }
    }
    private var readout: some View {
        Text(label).font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
    }
    var body: some View {
        VStack(spacing: 4) {
            if !suns {
                HStack {
                    Text(title)
                    Spacer()
                    readout
                }
            }
            HStack(spacing: 9) {
                if suns { Image(systemName: "sun.min").foregroundStyle(.secondary) }
                Slider(value: Binding(get: { value }, set: { next in
                    let scale = unit == .seconds ? 10.0 : 100.0
                    value = (next * scale).rounded() / scale
                }), in: range) { Text(title) }
                    .labelsHidden().accessibilityValue(label)
                if suns {
                    Image(systemName: "sun.max.fill").foregroundStyle(.secondary)
                    readout.frame(minWidth: 96, alignment: .trailing)
                }
            }
        }
    }
}

private struct RateLimit: View {
    let title: String
    @Binding var rate: Double

    // A logarithmic slider leaves room for both gradual changes and short transients.
    private var position: Binding<Double> {
        Binding(get: {
            rate <= 0 ? 1 : min(0.97, max(0, log(rate / 0.25) / log(200) * 0.97))
        }, set: { x in
            if x > 0.98 {
                rate = 0
            } else {
                let proposed = 0.25 * pow(200, min(1, x / 0.97))
                let step = proposed < 2 ? 0.05 : proposed < 10 ? 0.25 : 0.5
                rate = (proposed / step).rounded() * step
            }
        })
    }

    private var value: String { rate == 0 ? "No limit" : "\(Int((rate * 100).rounded()))%/s" }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: position) { Text(title) }.labelsHidden().accessibilityValue(value)
        }
    }
}
