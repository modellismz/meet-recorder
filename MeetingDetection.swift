import Cocoa
import CoreAudio
import ScreenCaptureKit
import UserNotifications

struct MeetingCandidate {
    let name: String
    let title: String
    var id: String { name + "|" + title }
}

final class MeetingDetector: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((Bool, String?) -> Void)?
    var onStatus: ((String) -> Void)?
    var isRecording: (() -> Bool)?
    var timer: Timer?
    var checking = false
    var lastCandidate: String?
    var absentPolls = 0
    var lastPrompt = Date.distantPast
    static func candidate(bundle: String, title: String, microphoneActive: Bool) -> MeetingCandidate? {
        let bundle = bundle.lowercased(); let lower = title.lowercased()
        if bundle.contains("zoom") && (microphoneActive || lower.contains("zoom meeting")) { return MeetingCandidate(name: "Zoom", title: title) }
        if bundle.contains("teams") && (microphoneActive || lower.contains("meeting")) { return MeetingCandidate(name: "Microsoft Teams", title: title) }
        if bundle.contains("webex") && microphoneActive { return MeetingCandidate(name: "Webex", title: title) }
        let browser = ["chrome", "dia", "safari", "arc", "firefox", "edge"].contains { bundle.contains($0) }
        guard browser else { return nil }
        let meet = lower.contains("meet.google.com/") || lower.contains("google meet") || lower.hasPrefix("meet - ") || lower.hasPrefix("meet – ")
        let otherCall = lower.contains("zoom meeting") || lower.contains("microsoft teams") || lower.contains("teams.microsoft.com")
        if meet || (microphoneActive && otherCall) { return MeetingCandidate(name: meet ? "Google Meet" : "Online meeting", title: title) }
        return nil
    }
    func enable() {
        let center = UNUserNotificationCenter.current(); center.delegate = self
        let record = UNNotificationAction(identifier: "RECORD", title: "Record meeting", options: [.foreground])
        let open = UNNotificationAction(identifier: "OPEN", title: "Open notes", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "MEETING", actions: [record, open], intentIdentifiers: [], options: [])])
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, _ in
            DispatchQueue.main.async { self?.onStatus?(allowed ? "Meeting reminders enabled" : "Allow notifications for Meet Recorder in System Settings to see meeting reminders.") }
        }
        timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in self?.poll() }
        poll()
    }
    func disable() { timer?.invalidate(); timer = nil }
    static func microphoneBundles() -> Set<String> {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr else { return [] }
        var bundles = Set<String>()
        for object in objects {
            var active: UInt32 = 0; var bytes = UInt32(MemoryLayout<UInt32>.size)
            var property = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(object, &property, 0, nil, &bytes, &active) == noErr, active != 0 else { continue }
            var value: Unmanaged<CFString>?
            property.mSelector = kAudioProcessPropertyBundleID; bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(object, &property, 0, nil, &bytes, &value) == noErr, let bundle = value?.takeRetainedValue() { bundles.insert(bundle as String) }
        }
        return bundles
    }
    func poll() {
        guard !checking, isRecording?() != true else { return }
        // Reuse the existing screen-recording grant; never prompt just to scan titles.
        guard CGPreflightScreenCaptureAccess() else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            do {
                let active = Self.microphoneBundles()
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                let candidate = content.windows.compactMap { window -> MeetingCandidate? in
                    guard let owner = window.owningApplication, owner.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
                    let microphone = active.contains { $0.lowercased().contains(owner.bundleIdentifier.lowercased()) || owner.bundleIdentifier.lowercased().contains($0.lowercased()) }
                    return Self.candidate(bundle: owner.bundleIdentifier, title: window.title ?? "", microphoneActive: microphone)
                }.first
                if let candidate {
                    absentPolls = 0
                    if lastCandidate == nil, Date().timeIntervalSince(lastPrompt) > 300 { notify(candidate); lastPrompt = Date() }
                    lastCandidate = candidate.id
                } else {
                    absentPolls += 1
                    if absentPolls >= 3 { lastCandidate = nil }
                }
            } catch { /* No permission prompts or repeated errors while idle. */ }
        }
    }
    func notify(_ candidate: MeetingCandidate) {
        let content = UNMutableNotificationContent(); content.title = "Record this meeting?"
        content.body = "\(candidate.name) detected. Open a meeting note or start recording when you are ready."
        content.categoryIdentifier = "MEETING"; content.sound = .default
        content.userInfo = ["meetingTitle": candidate.title]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "meeting-detected", content: content, trigger: nil))
        onStatus?("\(candidate.name) detected · ready to record")
    }
    func testReminder() { notify(MeetingCandidate(name: "Test meeting", title: "New meeting")) }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) { completionHandler([.banner, .sound, .list]) }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { self.onOpen?(response.actionIdentifier == "RECORD", response.notification.request.content.userInfo["meetingTitle"] as? String) }
        completionHandler()
    }
}
