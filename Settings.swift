import Cocoa
import ServiceManagement

final class SettingsController: NSWindowController {
    weak var app: AppDelegate?
    let myName = NSTextField()
    let aliases = NSTextField()
    let agent = NSPopUpButton()
    let language = NSPopUpButton()
    let spoken = NSPopUpButton()
    let asrProvider = NSPopUpButton()
    // Which stored value each row of the ASR popup means. The gateway row only exists when a gateway
    // is configured, so the titles and the keys are built together rather than counted by position.
    var asrKeys = ["local", "gateway", "openai"]
    let asrModel = NSComboBox()
    let gatewayASR = NSComboBox()
    let boost = NSPopUpButton()
    let openaiKey = NSSecureTextField()
    let gatewayKey = NSSecureTextField()
    let reminders = NSButton(checkboxWithTitle: "Offer to record when a meeting starts", target: nil, action: nil)
    let fallbackOpenAI = NSButton(checkboxWithTitle: "Use OpenAI if the gateway is unavailable", target: nil, action: nil)
    let login = NSButton(checkboxWithTitle: "Open at login, quietly in the menu bar", target: nil, action: nil)
    let feedback = Theme.label("Keys stay in a private file on this Mac.", size: 12, color: Theme.muted, lines: 0)
    init(app: AppDelegate) {
        self.app = app
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window); window.title = "Settings"; window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua); window.backgroundColor = Theme.paper; window.titlebarAppearsTransparent = true
        let defaults = app.defaults
        aliases.stringValue = defaults.string(forKey: "nameAliases") ?? "Model, P.Bank"; aliases.placeholderString = "Names, separated by commas"
        myName.stringValue = defaults.string(forKey: "myName") ?? ""; myName.placeholderString = aliases.stringValue.split(separator: ",").first.map(String.init)
        agent.addItems(withTitles: Agent.choices.map(\.1)); agent.selectItem(at: Agent.choices.firstIndex { $0.0 == defaults.string(forKey: "agent") } ?? 0)
        language.addItems(withTitles: ["English", "Thai"]); language.selectItem(withTitle: defaults.string(forKey: "outputLanguage") ?? "English")
        spoken.addItems(withTitles: ["Detect", "Thai", "English"]); let source = defaults.string(forKey: "sourceLanguage") ?? "auto"; spoken.selectItem(at: source == "th" ? 1 : source == "en" ? 2 : 0)
        let asrTitles = ["local": "This Mac (Whisper)", "gateway": Provider.gateway.label, "openai": "OpenAI"]
        asrKeys = ["local"] + (Endpoints.gatewayConfigured ? ["gateway"] : []) + ["openai"]
        asrProvider.addItems(withTitles: asrKeys.compactMap { asrTitles[$0] })
        asrProvider.selectItem(at: asrKeys.firstIndex(of: app.afterMeetingASR) ?? 0)
        asrProvider.target = self; asrProvider.action = #selector(asrChanged)
        gatewayASR.addItems(withObjectValues: Self.asrChoices(defaults.stringArray(forKey: "models.Gateway"), Endpoints.shared.model("asr", .gateway)))
        gatewayASR.stringValue = defaults.string(forKey: "gatewayASRModel") ?? Endpoints.shared.model("asr", .gateway)
        boost.addItems(withTitles: ["0 dB", "+3 dB", "+6 dB", "+9 dB"]); boost.selectItem(at: defaults.object(forKey: "micBoost") == nil ? 2 : min(3,max(0,defaults.integer(forKey: "micBoost") / 3)))
        for key in [openaiKey, gatewayKey] { key.placeholderString = "Leave blank to keep the saved key" }
        reminders.state = defaults.bool(forKey: "meetingReminders") ? .on : .off
        fallbackOpenAI.state = (defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true) ? .on : .off
        login.state = (StartupService.isEnabled || SMAppService.mainApp.status == .requiresApproval) ? .on : .off
        let test = NSButton(title: "Test", target: self, action: #selector(testReminder)), save = FilledButton(title: "Save", target: self, action: #selector(save))
        let refresh = NSButton(title: "Save and refresh models", target: self, action: #selector(refreshModels)); save.keyEquivalent = "\r"
        let groups: [[(String, NSControl)]] = [
            [("Your name", myName), ("Default attendees", aliases), ("Ask in", agent)],
            [("Minutes in", language), ("Spoken language", spoken), ("Transcribe with", asrProvider), ("Transcription model", asrModel), ("Live captions model", gatewayASR), ("Microphone boost", boost), ("", fallbackOpenAI)],
            [("OpenAI key", openaiKey), ("\(Provider.gateway.label) key", gatewayKey)],
            [("", reminders), ("", login)]
        ]
        let form = NSGridView(); form.rowSpacing = 8; form.columnSpacing = 12; form.yPlacement = .center
        for group in groups {
            for (index, (name, control)) in group.enumerated() {
                control.font = Theme.font("body", size: 12); control.setAccessibilityLabel(name.isEmpty ? nil : name)
                if !(control is NSButton) || control is NSPopUpButton { control.widthAnchor.constraint(equalToConstant: 320).isActive = true }
                if type(of: control) == NSTextField.self || control is NSSecureTextField { control.heightAnchor.constraint(equalToConstant: 26).isActive = true }
                let caption = Theme.label(name, size: 12, color: Theme.muted); caption.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = form.addRow(with: [caption, control === reminders ? Theme.stack([control, test]) : control])
                if index == 0 { row.topPadding = 14 }
            }
        }
        form.column(at: 0).xPlacement = .trailing; form.row(at: 0).topPadding = 0
        for button in [test, refresh] { Theme.button(button) }
        save.widthAnchor.constraint(equalToConstant: 88).isActive = true
        feedback.preferredMaxLayoutWidth = 440
        let buttons = Theme.stack([refresh, NSView(), save]), content = Theme.stack([form, feedback, buttons], vertical: true, spacing: 20)
        Theme.pin(content, in: window.contentView!, insets: NSEdgeInsets(top: 12, left: 24, bottom: 20, right: 24))
        for view in [feedback, buttons] { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        // Say what is missing, and that a restart is needed, instead of leaving a choice in the list
        // that cannot work. There is deliberately no "create the file for me" button: writing a
        // template would make Provider.configured true for placeholder values.
        if !Endpoints.gatewayConfigured { feedback.stringValue = Endpoints.missingText + " " + Endpoints.restartNotice }
        asrChanged(); window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    // Model IDs give the only hint, so the configured ASR model is always offered even when its name says nothing.
    static func isASR(_ name: String) -> Bool { let value = name.lowercased(); return ["asr", "whisper", "transcribe", "speech", "stt"].contains(where: value.contains) }
    static func asrChoices(_ cached: [String]?, _ configured: String) -> [String] {
        var list = (cached ?? []).filter(Self.isASR)
        if !configured.isEmpty, !list.contains(configured) { list.insert(configured, at: 0) }
        return list
    }
    @objc func asrChanged() {
        guard let app else { return }
        let provider = asrProvider.indexOfSelectedItem
        let gatewayASRModel = Endpoints.shared.model("asr", .gateway)
        let choices = asrKeys[safe: provider] == "gateway" ? Self.asrChoices(app.defaults.stringArray(forKey: "models.Gateway"), gatewayASRModel)
            : (app.defaults.stringArray(forKey: "models.OpenAI")?.filter(Self.isASR) ?? ["gpt-4o-transcribe", "gpt-4o-mini-transcribe"])
        asrModel.removeAllItems(); asrModel.addItems(withObjectValues: choices)
        let key = asrKeys[safe: provider] ?? "local"
        let savedProvider = app.afterMeetingASR
        // Each provider keeps its own ASR model so the OpenAI fallback never sends a gateway model ID.
        asrModel.stringValue = app.defaults.string(forKey: "asrModel." + key) ?? (savedProvider == key ? app.defaults.string(forKey: "asrModel") : nil)
            ?? (key == "gateway" ? gatewayASRModel : key == "openai" ? "gpt-4o-transcribe" : "whisper-turbo-q4")
        asrModel.isEnabled = provider != 0
    }
    @discardableResult func persist() -> Bool {
        guard let app else { return false }
        do {
            if !openaiKey.stringValue.isEmpty { try Secrets.save(openaiKey.stringValue, account: "OpenAI"); openaiKey.stringValue = "" }
            if !gatewayKey.stringValue.isEmpty { try Secrets.save(gatewayKey.stringValue, account: "Gateway"); gatewayKey.stringValue = "" }
            app.defaults.set(aliases.stringValue, forKey: "nameAliases"); app.defaults.set(myName.stringValue.isEmpty ? nil : myName.stringValue, forKey: "myName"); app.defaults.set(Agent.choices[agent.indexOfSelectedItem].0, forKey: "agent")
            app.defaults.set(language.titleOfSelectedItem, forKey: "outputLanguage")
            app.defaults.set(["auto","th","en"][spoken.indexOfSelectedItem], forKey: "sourceLanguage"); app.defaults.set(boost.indexOfSelectedItem * 3, forKey: "micBoost")
            let asrKey = asrKeys[safe: asrProvider.indexOfSelectedItem] ?? "local"
            app.defaults.set(asrKey, forKey: "asrProvider"); app.defaults.set(asrModel.stringValue, forKey: "asrModel"); app.defaults.set(asrModel.stringValue, forKey: "asrModel." + asrKey)
            app.defaults.set(gatewayASR.stringValue, forKey: "gatewayASRModel"); app.defaults.set(fallbackOpenAI.state == .on, forKey: "fallbackOpenAI")
            if app.defaults.bool(forKey: "meetingReminders") != (reminders.state == .on) {
                app.defaults.set(reminders.state == .on, forKey: "meetingReminders"); if reminders.state == .on { app.detector.enable() } else { app.detector.disable() }
            }
            if login.state == .on { try StartupService.enable() }
            else { try StartupService.disable() }
            if SMAppService.mainApp.status == .requiresApproval {
                feedback.stringValue = "Approve Meet Recorder in System Settings, General, Login Items."; return false
            }
            app.refresh(); feedback.stringValue = "Saved"; return true
        } catch { feedback.stringValue = error.localizedDescription; return false }
    }
    @objc func save() { if persist() { close() } }
    @objc func refreshModels() {
        guard persist(), let app else { return }
        feedback.stringValue = "Loading models…"
        Task { @MainActor in
            do {
                let models = try await APIClient.shared.models(.gateway); app.defaults.set(models, forKey: "models.Gateway")
                gatewayASR.removeAllItems(); gatewayASR.addItems(withObjectValues: Self.asrChoices(models, Endpoints.shared.model("asr", .gateway))); gatewayASR.stringValue = app.defaults.string(forKey: "gatewayASRModel") ?? Endpoints.shared.model("asr", .gateway)
                app.refresh(); asrChanged(); feedback.stringValue = "\(models.count) models available from \(Provider.gateway.label)"
            } catch { feedback.stringValue = error.localizedDescription }
        }
    }
    @objc func testReminder() { if persist() { app?.detector.testReminder() } }
}
