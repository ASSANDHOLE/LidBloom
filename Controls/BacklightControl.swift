import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// The Lid Bloom and Custom controls run in a sandboxed extension on macOS 26+.
// Both send requests to the app over ControlLink. Only the app writes to the LED.
// scripts/build-app.sh packages the extension in Lid Bloom.app/Contents/PlugIns.

@main
struct LidBloomControls: WidgetBundle {
    var body: some Widget {
        BacklightControl()
        CustomControl()
    }
}

// MARK: - Backlight

struct BacklightControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: ControlLink.kind, provider: BacklightValue()) { isOn in
            ControlWidgetToggle(isOn: isOn, action: SetBacklightIntent()) {
                Label("Lid Bloom", image: isOn ? "LogoLid" : "LogoLidOff")
            }
            .tint(.blue)
        }
        .displayName("Lid Bloom")
        .description("Turns the logo on the back of the lid on or off.")
    }
}

/// What the switch shows: the app's switch, or while the app isn't running, what it showed last.
struct BacklightValue: ControlValueProvider {
    var previewValue: Bool { true }

    func currentValue() async throws -> Bool {
        // The logo is lit unless something turned it off.
        await ContainingApp.currentState()?.isOn ?? true
    }
}

struct SetBacklightIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Turn Lid Bloom On or Off"
    static let description = IntentDescription("Turns the logo on the back of the lid on or off, through Lid Bloom.")

    @Parameter(title: "Lid Bloom")
    var value: Bool

    init() {}

    func perform() async throws -> some IntentResult {
        let result = try await ContainingApp.ask(value ? .turnOn : .turnOff)
        guard !result.paused else { throw ControlError.focus }
        guard result.isOn == value else { throw ControlError.busy }
        return .result()
    }
}

struct CustomControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: ControlLink.modeKind, provider: CustomValue()) { enabled in
            ControlWidgetToggle(isOn: enabled, action: SetCustomIntent()) {
                Label("Custom", image: "LogoLidCustom")
            } valueLabel: { custom in
                Text(custom ? "On" : "Off")
            }
            .tint(.blue)
        }
        .displayName("Custom")
        .description("Turn on your saved Custom lighting or switch back to macOS automatic lighting.")
    }
}

struct CustomValue: ControlValueProvider {
    var previewValue: Bool { true }
    func currentValue() async throws -> Bool {
        await ContainingApp.currentState()?.customEnabled ?? false
    }
}

struct SetCustomIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Use Custom Lighting"
    @Parameter(title: "Custom") var value: Bool

    func perform() async throws -> some IntentResult {
        guard try await ContainingApp.ask(.custom(value)).customEnabled == value
            else { throw ControlError.busy }
        return .result()
    }
}

// MARK: - Talking to Lid Bloom

enum ControlError: Error, CustomLocalizedStringResourceConvertible {
    case notResponding
    case busy, focus
    case unavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notResponding: "Lid Bloom didn't respond. Open Lid Bloom and try again."
        case .busy: "Lid Bloom is changing settings. Try again in a moment."
        case .focus: "Logo lighting is paused by Focus."
        case .unavailable: "This Mac has no illuminated logo."
        }
    }
}

/// Locate the containing app and share its last known state.
enum ContainingApp {
    /// The extension's bundle ID without `ControlLink.extensionSuffix`.
    static var bundleID: String {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.hasSuffix(ControlLink.extensionSuffix) ? String(id.dropLast(ControlLink.extensionSuffix.count)) : id
    }

    /// Lid Bloom.app is three levels above the extension bundle.
    static var url: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The app's current state, falling back to the cached value while it is closed.
    static func currentState() async -> ControlLink.State? {
        guard case .answered(let state) = ControlLink.send(.state, toApp: bundleID) else { return lastKnownState }
        lastKnownState = state
        return state
    }

    /// Launch Lid Bloom in the background if necessary and wait up to five seconds
    /// for its port. A delivered request may still complete after a timeout, so never resend it.
    static func ask(_ request: ControlLink.Request) async throws -> ControlLink.State {
        var outcome = ControlLink.send(request, toApp: bundleID)
        if outcome == .notRunning {
            let deadline = ContinuousClock.now + .seconds(5)
            await open()
            while outcome == .notRunning, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                outcome = ControlLink.send(request, toApp: bundleID)
            }
        }
        switch outcome {
        case .answered(let state):
            guard state.isAvailable else { throw ControlError.unavailable }
            lastKnownState = state
            return state
        case .notRunning:
            throw ControlError.notResponding
        case .noAnswer:
            throw ControlError.busy
        }
    }

    /// The extension caches the app's last reply in its own defaults.
    private static var lastKnownState: ControlLink.State? {
        get { (UserDefaults.standard.data(forKey: "LastKnownState")).flatMap(ControlLink.State.init(data:)) }
        set { UserDefaults.standard.set(newValue?.data, forKey: "LastKnownState") }
    }

    /// Open Lid Bloom in the background and wait for the launch to finish.
    private static func open() async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.arguments = ["--background"]
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
                continuation.resume()
            }
        }
    }
}
