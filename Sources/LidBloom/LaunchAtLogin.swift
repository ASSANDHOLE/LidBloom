import Foundation
import ServiceManagement

/// Registers the app as a login item. Only works when running from the .app bundle.
@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            guard service.status != .enabled else { return }
            if service.status != .requiresApproval {
                do {
                    try service.register()
                } catch {
                    guard service.status != .enabled else { return }
                    if service.status != .requiresApproval { throw RegistrationError(cause: error) }
                }
            }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } else if service.status == .enabled {
            try service.unregister()
        }
    }

    private struct RegistrationError: LocalizedError {
        let cause: Error
        var errorDescription: String? {
            "macOS couldn’t add Lid Bloom to Open at Login. \(cause.localizedDescription) "
            + "Open System Settings › General › Login Items & Extensions and add the copy in Applications."
        }
    }
}
