import Foundation

public enum DisplayRule: String, Codable, CaseIterable, Sendable {
    case system = "Follow macOS"
    case all = "All displays off"
    case builtIn = "Built-in display off"
}

/// Unlike a manual power change, this policy never changes LEBacklightMode.
/// An unknown display state alone is insufficient to trigger the rule.
public struct DisplayPolicy: Codable, Equatable, Sendable {
    public var rule: DisplayRule = .system
    public var musicBypass = false
    public init() {}

    public func applies(builtInAwake: Bool?, externalAwake: Bool?) -> Bool {
        switch rule {
        case .system: false
        case .all: builtInAwake == false && externalAwake == false
        case .builtIn: builtInAwake == false
        }
    }
}

struct DisplaySnapshot: Equatable {
    let builtIn: Bool?
    let external: Bool?
    let lidClosed: Bool
}

/// Music keeps only the sound follower running. The light remains dark until
/// the meter sees output. Closed-lid permission and Mac sleep are independent.
enum ScreenLighting: Equatable {
    case normal
    case dark
    case sound
}
