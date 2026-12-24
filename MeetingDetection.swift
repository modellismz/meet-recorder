import Cocoa
import CoreAudio
import ScreenCaptureKit

struct MeetingCandidate {
    let name: String
    let title: String
    var id: String { name + "|" + title }
    /// The tab title without Meet's own prefix, for the banner and the new note.
    var subject: String { title.replacingOccurrences(of: "^Meet [-–] ", with: "", options: .regularExpression) }
}

final class MeetingDetector: NSObject {
    var onOpen: ((Bool, String?) -> Void)?
    var onStatus: ((String) -> Void)?
    var isRecording: (() -> Bool)?
    var timer: Timer?
    var checking = false
    var lastCandidate: String?
    var absentPolls = 0
    var lastPrompt = Date.distantPast
    var banner: MeetingBanner?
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
        timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.poll() }
        poll()
    }
    func disable() { timer?.invalidate(); timer = nil; dismiss() }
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
        guard isRecording?() != true else { dismiss(); return }
        guard !checking else { return }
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
                    if absentPolls >= 3 { lastCandidate = nil; dismiss() }
                }
            } catch { /* No permission prompts or repeated errors while idle. */ }
        }
    }
    func notify(_ candidate: MeetingCandidate) {
        dismiss()
        banner = MeetingBanner(candidate) { [weak self] record in self?.dismiss(); if let record { self?.onOpen?(record, candidate.subject) } }
        banner?.orderFrontRegardless()
        onStatus?("\(candidate.name) detected, ready to record")
    }
    func dismiss() { banner?.close(); banner = nil }
    func testReminder() { notify(MeetingCandidate(name: "Test meeting", title: "New meeting")) }
}

/// Floats over the call, on every space and over a full-screen window, and never takes the keyboard from it.
/// It leaves when the person answers, when the meeting window is gone, or after a minute and a half.
final class MeetingBanner: NSPanel {
    let record = FilledButton(title: "Record", target: nil, action: nil)
    private let answer: (Bool?) -> Void
    /// Answers true to record, false to open notes only, nil to be left alone.
    init(_ meeting: MeetingCandidate, answer: @escaping (Bool?) -> Void) {
        self.answer = answer
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; hidesOnDeactivate = false; isReleasedWhenClosed = false
        isOpaque = false; backgroundColor = .clear; appearance = NSAppearance(named: .darkAqua); setAccessibilityLabel("Record this meeting?")
        let icon = NSImageView(image: NSApp.applicationIconImage), notes = NSButton(title: "Notes only", target: self, action: #selector(openNotes))
        Theme.button(notes); record.target = self; record.action = #selector(startRecording)
        icon.widthAnchor.constraint(equalToConstant: 36).isActive = true; icon.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let subject = Theme.label(meeting.name + (meeting.subject.isEmpty ? "" : ", " + meeting.subject), size: 12, color: Theme.muted), consent = Theme.label("Tell everyone before you record.", size: 11, color: Theme.muted)
        subject.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true
        let words = Theme.stack([Theme.label("Record this meeting?", size: 14, role: "display"), subject, consent], vertical: true, spacing: 1)
        record.widthAnchor.constraint(equalToConstant: 84).isActive = true
        let row = Theme.stack([icon, words, notes, record, Theme.icon("xmark", "Dismiss", self, #selector(dismiss))], spacing: 12)
        row.setCustomSpacing(8, after: notes); row.setCustomSpacing(4, after: record)
        let surface = SurfaceView("panel", radius: 14, holding: row, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 8))
        surface.layer?.borderWidth = 1; surface.layer?.borderColor = Theme.color("rule").cgColor
        contentView = surface; setContentSize(surface.fittingSize)
        if let screen = NSScreen.main?.visibleFrame { setFrameOrigin(NSPoint(x: screen.maxX - frame.width - 16, y: screen.maxY - frame.height - 12)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in if self?.isVisible == true { self?.dismiss() } }
    }
    override var canBecomeKey: Bool { true }
    /// The first click on a window without focus only focuses it. Here it has to press the button.
    override func sendEvent(_ event: NSEvent) { if event.type == .leftMouseDown { makeKey() }; super.sendEvent(event) }
    @objc private func startRecording() { answer(true) }
    @objc private func openNotes() { answer(false) }
    @objc private func dismiss() { answer(nil) }
}
