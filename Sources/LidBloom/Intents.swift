import AppIntents
import LidBloomCore

/// The unconfigured intent is false when Focus ends. Offer an enabled filter
/// in System Settings so adding one does not require a second automation.
struct LogoFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Pause Lid Bloom"
    static let description = IntentDescription("Keep the logo dark during this Focus, then restore your lighting.")
    @Parameter(title: "Pause Lid Bloom", default: false) var pause: Bool

    var displayRepresentation: DisplayRepresentation {
        pause ? "Pause Lid Bloom" : "Use saved lighting"
    }

    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [LogoFocusFilter] {
        let filter = LogoFocusFilter()
        filter.pause = true
        return [filter]
    }

    @MainActor func perform() async throws -> some IntentResult {
        AppDelegate.shared.applyFocus(pause)
        return .result()
    }
}

enum LightingMode: String, AppEnum {
    case automatic, custom
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Logo lighting"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .automatic: "Default", .custom: "Custom"
    ]
}

enum LightingActionError: Error, CustomLocalizedStringResourceConvertible {
    case paused, failed
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .paused: "Logo lighting is paused by Focus."
        case .failed: "Lid Bloom could not apply this setting. Open Lid Bloom to check the current state."
        }
    }
}

struct PowerIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Logo Power"
    @Parameter(title: "Light on") var enabled: Bool
    @MainActor func perform() async throws -> some IntentResult {
        let model = await AppDelegate.shared.ready()
        await model.waitForPower()
        guard !model.focused else { throw LightingActionError.paused }
        guard model.setPower(enabled) else { throw LightingActionError.failed }
        await model.waitForPower()
        guard model.powered == enabled else { throw LightingActionError.failed }
        return .result()
    }
}

struct ModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Logo Mode"
    @Parameter(title: "Mode") var mode: LightingMode
    @MainActor func perform() async throws -> some IntentResult {
        let model = await AppDelegate.shared.ready()
        guard model.available else { throw LightingActionError.failed }
        model.preferences.useDefault = mode == .automatic
        return .result()
    }
}

struct BrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Logo Brightness"
    static let description = IntentDescription("Switch to Custom and set the brightness without turning on a dark logo.")
    @Parameter(title: "Brightness (%)", inclusiveRange: (1, 100)) var percent: Int
    @MainActor func perform() async throws -> some IntentResult {
        let model = await AppDelegate.shared.ready()
        guard model.available else { throw LightingActionError.failed }
        var p = model.preferences
        p.brightness = Double(percent) / 100
        p.battery = false
        p.useDefault = false
        model.preferences = p
        return .result()
    }
}
