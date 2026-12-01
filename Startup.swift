import Cocoa
import ServiceManagement

// macOS owns login registration; the app owns whether its workspace becomes visible.
enum StartupService {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var status: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "Enabled"
        case .requiresApproval: return "Waiting for Login Items approval"
        case .notRegistered: return "Disabled"
        case .notFound: return "App service not found"
        @unknown default: return "Unknown"
        }
    }
    static var shouldStartQuietly: Bool {
        if CommandLine.arguments.contains("--show-workspace") { return false }
        return UserDefaults.standard.bool(forKey: "startInMenuBar") || CommandLine.arguments.contains("--background")
    }
    static func enable() throws {
        if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        UserDefaults.standard.set(true, forKey: "startInMenuBar")
    }
    static func disable() throws {
        if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval { try SMAppService.mainApp.unregister() }
        UserDefaults.standard.set(false, forKey: "startInMenuBar")
    }
}
