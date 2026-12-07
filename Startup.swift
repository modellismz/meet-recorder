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
    /// Whether the setting asks for a quiet start at login. It is not, on its own, a reason to hide
    /// the workspace: this used to hide it on every launch, so opening the app from Finder or Spotlight
    /// put nothing on screen and the menu-bar icon was the only way in, behind the notch on a small screen.
    static var startsQuietlyAtLogin: Bool { UserDefaults.standard.bool(forKey: "startInMenuBar") }
    /// macOS marks the open event of a login launch, including one SMAppService makes; a launch by the
    /// person carries no mark. SMAppService cannot pass arguments, so this is the only signal there is.
    static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
    /// Read while the open event is being handled (applicationDidFinishLaunching), or the event is gone.
    static func shouldStartQuietly(launchedAsLoginItem: Bool) -> Bool {
        if CommandLine.arguments.contains("--show-workspace") { return false }
        if CommandLine.arguments.contains("--background") { return true }
        return startsQuietlyAtLogin && launchedAsLoginItem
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
