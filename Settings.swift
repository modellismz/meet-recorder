import Cocoa
import ServiceManagement

final class SettingsController: NSWindowController {
    weak var app: AppDelegate?
    let aliases = NSTextField()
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
    let reminders = NSButton(checkboxWithTitle: "Remind me when a meeting window is detected", target: nil, action: nil)
    let fallbackOpenAI = NSButton(checkboxWithTitle: "Fall back to OpenAI if the gateway endpoint is unavailable", target: nil, action: nil)
    let login = NSButton(checkboxWithTitle: "Open at login · start quietly in the menu bar", target: nil, action: nil)
    let feedback = NSTextField(wrappingLabelWithString: "Keys stay in macOS Keychain. Leave either key blank to keep its saved value.")
    init(app: AppDelegate) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 530, height: 730), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window); window.title = "Meet Recorder Settings"; window.isReleasedWhenClosed = false
        let defaults = app.defaults
        aliases.stringValue = defaults.string(forKey: "nameAliases") ?? "Model, P.Bank"; aliases.placeholderString = "Default attendee names / aliases"
        language.addItems(withTitles: ["English", "Thai"]); language.selectItem(withTitle: defaults.string(forKey: "outputLanguage") ?? "English")
        spoken.addItems(withTitles: ["Auto detect", "Thai", "English"]); let source = defaults.string(forKey: "sourceLanguage") ?? "auto"; spoken.selectItem(at: source == "th" ? 1 : source == "en" ? 2 : 0)
        let asrTitles = ["local": "On this Mac · Whisper", "gateway": "Gateway endpoint", "openai": "OpenAI"]
        asrKeys = ["local"] + (Endpoints.gatewayConfigured ? ["gateway"] : []) + ["openai"]
        asrProvider.addItems(withTitles: asrKeys.compactMap { asrTitles[$0] })
        asrProvider.selectItem(at: asrKeys.firstIndex(of: app.afterMeetingASR) ?? 0)
        asrProvider.target = self; asrProvider.action = #selector(asrChanged)
        asrModel.isEditable = true; asrModel.completes = true; asrModel.setAccessibilityLabel("Post-meeting ASR model")
        gatewayASR.isEditable = true; gatewayASR.completes = true; gatewayASR.setAccessibilityLabel("Server live ASR model")
        gatewayASR.addItems(withObjectValues: Self.asrChoices(defaults.stringArray(forKey: "models.Gateway"), Endpoints.shared.model("asr", .gateway)))
        gatewayASR.stringValue = defaults.string(forKey: "gatewayASRModel") ?? Endpoints.shared.model("asr", .gateway)
        boost.addItems(withTitles: ["0 dB", "+3 dB", "+6 dB", "+9 dB"]); boost.selectItem(at: defaults.object(forKey: "micBoost") == nil ? 2 : min(3,max(0,defaults.integer(forKey: "micBoost") / 3)))
        openaiKey.placeholderString = "OpenAI key · leave blank to keep saved key"; openaiKey.setAccessibilityLabel("OpenAI API key")
        gatewayKey.placeholderString = "Gateway endpoint key · leave blank to keep saved key"; gatewayKey.setAccessibilityLabel("Gateway endpoint API key")
        reminders.state = defaults.bool(forKey: "meetingReminders") ? .on : .off
        fallbackOpenAI.state = (defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true) ? .on : .off
        login.state = (StartupService.isEnabled || SMAppService.mainApp.status == .requiresApproval) ? .on : .off
        let header = NSTextField(labelWithString: "Processing & privacy"); header.font = .systemFont(ofSize: 18, weight: .semibold)
        let caption = NSTextField(wrappingLabelWithString: "Live translation is optional. When it is off, Generate MoM transcribes with the server ASR model selected below, then the selected MoM model receives transcript text and your meeting notes. Choose On this Mac · Whisper to keep audio on this computer.")
        caption.font = .systemFont(ofSize: 11); caption.textColor = .secondaryLabelColor
        func label(_ text: String) -> NSTextField { let field = NSTextField(labelWithString: text); field.font = .systemFont(ofSize: 11, weight: .medium); return field }
        let general = NSGridView(views: [[label("Default attendees"), aliases], [label("MoM language"), language], [label("Spoken language"), spoken], [label("Microphone mix boost"), boost], [label("After-meeting ASR"), asrProvider], [label("ASR model"), asrModel], [label("Server live ASR"), gatewayASR]])
        general.rowSpacing = 10; general.columnSpacing = 14
        let keyHeader = label("API connections · endpoint and model IDs come from endpoints.json")
        let reminderTest = NSButton(title: "Test meeting reminder", target: self, action: #selector(testReminder)); reminderTest.bezelStyle = .rounded
        let save = NSButton(title: "Save", target: self, action: #selector(save)); save.bezelStyle = .rounded; save.keyEquivalent = "\r"
        let refresh = NSButton(title: "Save & refresh server models", target: self, action: #selector(refreshModels)); refresh.bezelStyle = .rounded
        let buttons = NSStackView(views: [save, refresh]); buttons.spacing = 10
        feedback.font = .systemFont(ofSize: 11); feedback.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [header, caption, general, fallbackOpenAI, keyHeader, openaiKey, gatewayKey, reminders, login, reminderTest, feedback, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14; stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24), stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24)])
        for view in [caption, general, openaiKey, gatewayKey, feedback] { view.translatesAutoresizingMaskIntoConstraints = false; view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        aliases.translatesAutoresizingMaskIntoConstraints = false; aliases.widthAnchor.constraint(equalToConstant: 300).isActive = true
        window.center()
        // Say what is missing, and that a restart is needed, instead of leaving a choice in the list
        // that cannot work. There is deliberately no "create the file for me" button: writing a
        // template would make Provider.configured true for placeholder values.
        if !Endpoints.gatewayConfigured { feedback.stringValue = Endpoints.missingText + " " + Endpoints.restartNotice }
        asrChanged()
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
            app.defaults.set(aliases.stringValue, forKey: "nameAliases"); app.defaults.set(language.titleOfSelectedItem, forKey: "outputLanguage")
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
                feedback.stringValue = "Approve Meet Recorder in System Settings → General → Login Items."; return false
            }
            app.notesController?.updatePrivacy(); feedback.stringValue = "Saved · keys are in Keychain"; return true
        } catch { feedback.stringValue = error.localizedDescription; return false }
    }
    @objc func save() { if persist() { close() } }
    @objc func refreshModels() {
        guard persist(), let app else { return }
        feedback.stringValue = "Loading server models…"
        Task { @MainActor in
            do {
                let models = try await APIClient.shared.models(.gateway); app.defaults.set(models, forKey: "models.Gateway")
                gatewayASR.removeAllItems(); gatewayASR.addItems(withObjectValues: Self.asrChoices(models, Endpoints.shared.model("asr", .gateway))); gatewayASR.stringValue = app.defaults.string(forKey: "gatewayASRModel") ?? Endpoints.shared.model("asr", .gateway)
                app.notesController?.refreshModelChoices(); asrChanged(); feedback.stringValue = "Connected · \(models.count) server models available"
            } catch { feedback.stringValue = error.localizedDescription }
        }
    }
    @objc func testReminder() { if persist() { app?.detector.testReminder() } }
}
