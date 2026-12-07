import Cocoa
import UniformTypeIdentifiers

private enum Phase { case idle, starting, recording, saving, generating, cancelling }

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    let recorder = Recorder()
    let titleLabel = NSTextField(labelWithString: "Meet Recorder")
    let status = NSTextField(wrappingLabelWithString: "Ready to record")
    let clock = NSTextField(labelWithString: "00:00:00")
    let systemLabel = NSTextField(labelWithString: "System")
    let micLabel = NSTextField(labelWithString: "Mic")
    let systemMeter = NSLevelIndicator()
    let micMeter = NSLevelIndicator()
    let mic = NSButton(checkboxWithTitle: "Include microphone", target: nil, action: nil)
    let record = NSButton(title: "Record", target: nil, action: nil)
    let generate = NSButton(title: "Generate MoM", target: nil, action: nil)
    let choose = NSButton(title: "Choose recording…", target: nil, action: nil)
    let reveal = NSButton(title: "Show in Finder", target: nil, action: nil)
    let copy = NSButton(title: "Copy MoM", target: nil, action: nil)
    let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    let notesButton = NSButton(title: "Notes", target: nil, action: nil)
    var notesStore: NotesStore?
    var notesController: NotesController?
    let settings = NSButton()
    let fileLabel = NSTextField(labelWithString: "No recording selected")
    let progress = NSProgressIndicator()
    private var phase: Phase = .idle
    var started: Date?
    var timer: Timer?
    var selected: URL?
    var minutes: URL?
    var minutesText: URL?
    var process: Process?
    var questionProcess: Process?
    /// A question runs in its own child process, outside the recording/generating phase, so it
    /// needs its own flag: without one, Generate MoM stayed enabled while a question was in flight
    /// and two children could write the same bundle's Python cache with the same credentials.
    var asking = false
    var pipelineError: String?
    var captureIssue: String?
    let defaults = UserDefaults.standard
    var summaryProvider = Provider.stored(UserDefaults.standard.string(forKey: "summaryProvider"))
    var isBusy: Bool { phase != .idle }
    var recordingNoteID: String?
    var generationNoteID: String?
    var liveSession: LiveTranslation?
    var gatewayLive: GatewayLiveTranslation?
    var liveCollector: LiveCollector?
    let detector = MeetingDetector()
    var statusItem: NSStatusItem?
    var settingsController: SettingsController?
    var runtime: [String: String] = [:]
    /// With no gateway configured there is nothing to send audio to, so the safe default is the
    /// on-device transcriber. The old default was the gateway unconditionally, which meant a first
    /// run with no endpoints.json failed after recording instead of transcribing locally.
    var afterMeetingASR: String { defaults.string(forKey: "asrProvider") ?? (Endpoints.gatewayConfigured ? "gateway" : "local") }

    // 3.2 moved the gateway provider to the endpoint in endpoints.json. Adopt its models once, then keep the user's choice.
    func migrateProviderDefaults() {
        guard !defaults.bool(forKey: "providerMigration3_2"), Provider.gateway.configured else { return }
        let asrID = Endpoints.shared.model("asr", .gateway), textID = Endpoints.shared.model("llm", .gateway)
        defaults.set("gateway", forKey: "asrProvider")
        defaults.set(Provider.gateway.rawValue, forKey: "summaryProvider")
        // A model ID is stored only when it is a real one, so a half-filled endpoints file cannot
        // leave the preferences holding an example string as if it were a model.
        if Endpoints.usable(asrID) {
            defaults.set(asrID, forKey: "asrModel"); defaults.set(asrID, forKey: "asrModel.gateway")
        }
        if Endpoints.usable(textID) { defaults.set(textID, forKey: "model.Gateway") }
        defaults.removeObject(forKey: "models.Gateway")  // any cached IDs belong to a different endpoint
        defaults.set(true, forKey: "providerMigration3_2")
        summaryProvider = .gateway
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let quiet = StartupService.shouldStartQuietly(launchedAsLoginItem: StartupService.launchedAsLoginItem)
        migrateProviderDefaults()
        if !summaryProvider.configured { summaryProvider = .openai }  // no endpoints.json → keep OpenAI/Codex usable
        if let url = Bundle.main.url(forResource: "runtime", withExtension: "json"), let data = try? Data(contentsOf: url) {
            runtime = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        }
        let menu = NSMenu(); let root = NSMenuItem(); menu.addItem(root); let items = NSMenu()
        items.addItem(withTitle: "New meeting", action: #selector(newMeeting), keyEquivalent: "n").target = self
        items.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        items.addItem(withTitle: "Recording permissions…", action: #selector(openPermissions), keyEquivalent: "").target = self
        items.addItem(.separator()); items.addItem(withTitle: "Quit Meet Recorder", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        root.submenu = items
        let editRoot = NSMenuItem(); let edit = NSMenu(title: "Edit"); editRoot.title = "Edit"; editRoot.submenu = edit; menu.addItem(editRoot)
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"), ("Save", "saveCurrentNote:", "s")] {
            let item = edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
            if action == "saveCurrentNote:" { item.target = self }
        }
        NSApp.mainMenu = menu
        do {
            let store = try NotesStore(); notesStore = store; try store.importHistory(from: recordingsRoot)
            let workspace = NotesController(store: store, app: self); notesController = workspace; window = workspace.window
            if store.notes.isEmpty { workspace.addNote() }
        } catch {
            let alert = NSAlert(error: error); alert.runModal(); NSApp.terminate(nil); return
        }
        recorder.callback = { [weak self] message in
            guard let self else { return }; self.captureIssue = message; self.status.stringValue = "Capture interrupted: " + message
            if self.phase == .recording { self.stopRecording() }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Meet Recorder")
        let tray = NSMenu()
        tray.addItem(withTitle: "Open meeting notes", action: #selector(showNotes), keyEquivalent: "").target = self
        tray.addItem(withTitle: "Record / Stop & Save", action: #selector(toggleRecord), keyEquivalent: "").target = self
        tray.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "").target = self
        tray.addItem(.separator()); tray.addItem(withTitle: "Quit Meet Recorder", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        statusItem?.menu = tray
        detector.isRecording = { [weak self] in self?.isBusy == true }
        detector.onStatus = { [weak self] message in if self?.isBusy == false { self?.status.stringValue = message } }
        detector.onOpen = { [weak self] record, title in
            guard let self else { return }; self.showNotes()
            if !self.isBusy {
                self.notesController?.addNote()
                if let title, !title.isEmpty { self.notesController?.titleField.stringValue = title; self.notesController?.changed(); _ = self.notesController?.flush() }
                if record { self.begin() }
            }
        }
        if defaults.object(forKey: "meetingReminders") == nil { defaults.set(true, forKey: "meetingReminders") }
        if defaults.bool(forKey: "meetingReminders") { detector.enable() }
        refresh()
        if quiet { enterBackground() } else { showNotes() }
    }
    @objc func newMeeting() { showNotes(); notesController?.addNote() }
    @objc func saveCurrentNote() { _ = notesController?.flush() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showNotes(); return true }

    func refresh() {
        let idle = phase == .idle && !asking
        record.title = phase == .recording ? "Stop & Save" : phase == .saving ? "Saving…" : "Record"
        record.isEnabled = idle || phase == .recording; record.contentTintColor = Theme.color("accent-ink"); record.bezelColor = phase == .recording ? Theme.color("danger") : Theme.accent
        clock.isHidden = phase != .recording && phase != .starting && phase != .saving
        mic.isEnabled = idle; settings.isEnabled = idle; choose.isEnabled = idle
        reveal.isEnabled = idle && selected.map { FileManager.default.fileExists(atPath: $0.path) } == true
        generate.title = notesController?.current?.mom == nil ? "Generate MoM" : "Regenerate MoM"
        generate.isEnabled = idle && !asking && selected.map { FileManager.default.fileExists(atPath: $0.path) } == true
        copy.isEnabled = notesController?.current != nil
        let cancellable = phase == .generating || asking
        cancel.isHidden = !cancellable && phase != .cancelling; cancel.isEnabled = phase == .generating || asking
        progress.isHidden = !cancellable && phase != .cancelling
        notesController?.setBusy(!idle)
        statusItem?.button?.contentTintColor = phase == .recording ? .systemRed : nil
    }

    @objc func toggleRecord() { if phase == .recording { stopRecording() } else if phase == .idle { begin() } }
    func begin() {
        guard phase == .idle, let workspace = notesController else { return }
        do { recordingNoteID = try workspace.ensureRecordingNote() } catch { showError(error); return }
        captureIssue = nil; phase = .starting; status.stringValue = "Preparing audio permissions…"; refresh()
        recorder.microphoneBoostDB = defaults.object(forKey: "micBoost") == nil ? 6 : defaults.float(forKey: "micBoost")
        Task { @MainActor in
            do {
                if workspace.live.state == .on {
                    let provider = workspace.liveProvider.indexOfSelectedItem == 1 ? Provider.gateway : .openai
                    guard !(try Secrets.read(provider.account)).isEmpty else { throw RecorderError.message("Add the " + provider.account + " API key in Settings before enabling live translation.") }
                }
                try await recorder.start(includeMic: mic.state == .on)
                started = Date(); phase = .recording; status.stringValue = "● Recording · notes save automatically"
                if workspace.live.state == .on, let id = recordingNoteID {
                    let collector = LiveCollector(workspace: workspace, noteID: id); liveCollector = collector
                    let target = workspace.targetLanguage.indexOfSelectedItem == 0 ? "th" : "en"
                    if workspace.liveProvider.indexOfSelectedItem == 0 {
                        let session = LiveTranslation(); session.onEntry = { collector.receive($0) }; session.onStatus = { [weak self] in self?.status.stringValue = $0 }
                        try session.start(includeMic: mic.state == .on, target: target); liveSession = session
                        recorder.onPCM = { [weak session] pcm, speaker in session?.append(pcm, speaker: speaker) }
                    } else {
                        let session = GatewayLiveTranslation(asrModel: defaults.string(forKey: "gatewayASRModel") ?? Endpoints.shared.model("asr", .gateway), textModel: defaults.string(forKey: "model.Gateway") ?? Endpoints.shared.model("llm", .gateway), target: target == "th" ? "Thai" : "English")
                        session.onEntry = { collector.receive($0) }; session.onStatus = { [weak self] in self?.status.stringValue = $0 }; gatewayLive = session
                        recorder.onPCM = { [weak session] pcm, speaker in session?.append(pcm, speaker: speaker) }
                        status.stringValue = "● Recording · local-server captions in ~8-second batches"
                    }
                }
                let ticker = Timer(timeInterval: 0.2, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
                RunLoop.main.add(ticker, forMode: .common); timer = ticker; refresh()
            } catch {
                if phase == .recording { captureIssue = error.localizedDescription; stopRecording() }
                else { phase = .idle; status.stringValue = "Could not start recording"; refresh(); showError(error) }
            }
        }
    }
    @objc func tick() {
        guard let date = started else { return }
        let seconds = Int(Date().timeIntervalSince(date))
        clock.stringValue = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        let (system, microphone, _, _) = recorder.levels()
        systemMeter.doubleValue = min(1, max(0, (20 * log10(Double(max(system, 0.0001))) + 60) / 60))
        micMeter.doubleValue = min(1, max(0, (20 * log10(Double(max(microphone, 0.0001))) + 60) / 60))
        if seconds % 5 == 0, let space = try? recordingsRoot.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, space < 128_000_000 {
            captureIssue = "Recording stopped because storage is nearly full."
            stopRecording()
        }
    }
    func stopRecording() {
        guard phase == .recording else { return }
        phase = .saving; timer?.invalidate(); timer = nil; status.stringValue = "Saving compressed audio…"; refresh()
        let id = recordingNoteID; let realtime = liveSession; let gateway = gatewayLive; let collector = liveCollector
        liveSession = nil; gatewayLive = nil; liveCollector = nil
        Task { @MainActor in
            do {
                let url = try await recorder.stop(); recorder.onPCM = nil
                if let id { try notesController?.attachAudio(url, to: id) }
                select(url); status.stringValue = captureIssue == nil ? "Recording saved · generate MoM when ready" : "Partial recording saved · " + (captureIssue ?? "")
            } catch { status.stringValue = "Save incomplete · source audio retained"; showError(error) }
            started = nil; phase = .idle; refresh()
            if let realtime { await realtime.finish() }
            if let gateway { await gateway.finish() }
            collector?.flush()
        }
    }
    func select(_ url: URL) {
        selected = url; minutes = nil; minutesText = nil
        defaults.set(url.path, forKey: "lastAudio")
        let latest = url.deletingLastPathComponent().appendingPathComponent("Minutes/latest.json")
        if let data = try? Data(contentsOf: latest), let entry = try? JSONDecoder().decode([String: String].self, from: data), entry["audio"] == url.path,
           let path = entry["html"], FileManager.default.fileExists(atPath: path) {
            minutes = URL(fileURLWithPath: path); minutesText = entry["text"].map { URL(fileURLWithPath: $0) }
        }
        refresh()
    }
    @objc func chooseRecording() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .movie]
        panel.directoryURL = recordingsRoot
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { guard let self, let workspace = self.notesController else { return }
                do {
                    if workspace.current?.audio != nil || workspace.current == nil { workspace.addNote() }
                    if let id = workspace.currentID { try workspace.attachAudio(url, to: id) }
                    self.select(url); self.status.stringValue = "Audio attached · generate MoM when ready"
                } catch { self.showError(error) } }
        }
    }
    @objc func revealRecording() {
        guard let selected else { return }
        guard FileManager.default.fileExists(atPath: selected.path) else {
            refresh()
            showError(RecorderError.message("The recording was moved or removed. Use Choose recording… to select it again."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([selected])
    }
    @objc func generateOrOpen() { runPipeline() }
    @objc func regenerate() { guard phase == .idle, selected != nil else { return }; runPipeline() }
    func runPipeline() {
        guard !asking, phase == .idle, let audio = selected,
              let python = runtime["python"], let model = runtime["model"], let codex = runtime["codex"],
              let script = Bundle.main.url(forResource: "mom_pipeline", withExtension: "py") else {
            showError(RecorderError.message("The MoM runtime is missing. Rebuild the app in its project folder.")); return
        }
        for path in ([python, model] + (summaryProvider == .codex ? [codex] : [])) where !FileManager.default.fileExists(atPath: path) {
            showError(RecorderError.message("Required runtime not found: \(path)")); return
        }
        guard let workspace = notesController, workspace.flush(), let note = workspace.current else { return }
        generationNoteID = note.id
        let process = Process(); let pipe = Pipe(); let input = Pipe()
        process.executableURL = URL(fileURLWithPath: python)
        let language = defaults.string(forKey: "outputLanguage") ?? "English"
        process.arguments = ["-u", script.path, "--audio", audio.path, "--model", model, "--codex", codex,
                             "--title", note.title,
                             "--names", note.attendees ?? defaults.string(forKey: "nameAliases") ?? "",
                             "--language", language, "--source-language", defaults.string(forKey: "sourceLanguage") ?? "auto",
                             "--provider", summaryProvider == .codex ? "codex" : summaryProvider == .gateway ? "gateway" : "openai",
                             "--llm-model", workspace.model.stringValue,
                             "--asr-provider", afterMeetingASR,
                             "--asr-model", defaults.string(forKey: "asrModel") ?? Endpoints.shared.model("asr", .gateway),
                             "--request-config-stdin"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // Python writing byte code into Contents/Resources after signing breaks the bundle seal, so the child never writes it.
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = environment; process.standardOutput = pipe; process.standardError = pipe; process.standardInput = input
        self.process = process; pipelineError = nil; minutes = nil; minutesText = nil
        phase = .generating; progress.doubleValue = 0; status.stringValue = "Starting transcription…"; refresh()
        do {
            var credentials: [String: String] = [:]
            let asr = afterMeetingASR
            // The OpenAI fallback is opt-out; both keys are read so the pipeline can switch providers.
            let fallback = defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true
            if summaryProvider == .gateway || asr == "gateway" || fallback { credentials["Gateway"] = try Secrets.read("Gateway") }
            if summaryProvider == .openai || asr == "openai" || fallback { credentials["OpenAI"] = try Secrets.read("OpenAI") }
            let request: [String: Any] = ["credentials": credentials, "notes": note.body, "fallbackOpenAI": fallback,
                "asrModels": ["gateway": defaults.string(forKey: "asrModel.gateway") ?? Endpoints.shared.model("asr", .gateway),
                              "openai": defaults.string(forKey: "asrModel.openai") ?? Endpoints.shared.model("asr", .openai)],
                "llmModels": ["gateway": defaults.string(forKey: "model.Gateway") ?? Endpoints.shared.model("llm", .gateway),
                              "openai": defaults.string(forKey: "model.OpenAI") ?? Endpoints.shared.model("llm", .openai)]]
            let config = try JSONSerialization.data(withJSONObject: request)
            try process.run(); try input.fileHandleForWriting.write(contentsOf: config); try input.fileHandleForWriting.close()
        }
        catch { if process.isRunning { process.terminate() }; try? input.fileHandleForWriting.close(); self.process = nil; phase = .idle; refresh(); showError(error); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            while true {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer.prefix(upTo: newline); buffer.removeSubrange(...newline)
                    if let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                        DispatchQueue.main.async { self?.handle(event) }
                    }
                }
            }
            process.waitUntilExit()
            let code = process.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                let cancelled = self.phase == .cancelling || code == 130
                self.process = nil; self.phase = .idle; self.refresh()
                if cancelled { self.status.stringValue = "Cancelled · transcript progress is saved" }
                else if code != 0 { self.status.stringValue = "Generation stopped · retry to resume"; self.showError(RecorderError.message(self.pipelineError ?? "MoM generation failed. Check Codex login and available disk space.")) }
                else if self.minutes == nil { self.showError(RecorderError.message("Generation finished without a MoM file. Retry.")) }
            }
        }
    }
    /// One question about the open meeting, answered by the same child process and the same provider
    /// rules as Generate MoM. That reuse is the point: a question cannot spend more than its budget,
    /// bypass the provider breaker, or fall back to another provider without the user's consent.
    func ask(_ question: String, transcript: String, minutes: String, note: MeetingNote,
             onAnswer: @escaping ([String: Any]) -> Void, onRefusal: @escaping (String) -> Void) {
        guard questionProcess == nil else { onRefusal("A question is already on its way."); return }
        guard let python = runtime["python"],
              let script = Bundle.main.url(forResource: "mom_pipeline", withExtension: "py") else {
            onRefusal("The MoM runtime is missing. Rebuild the app in its project folder."); return
        }
        let provider: Provider = summaryProvider == .openai ? .openai : .gateway
        let fallback = defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true
        var credentials: [String: String] = [:]
        do {
            if provider == .gateway || fallback { credentials["Gateway"] = try Secrets.read("Gateway") }
            if provider == .openai || fallback { credentials["OpenAI"] = try Secrets.read("OpenAI") }
        } catch { onRefusal(error.localizedDescription); return }
        let process = Process(); let pipe = Pipe(); let input = Pipe()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", script.path, "--audio", note.audio ?? "/dev/null",
                             "--model", runtime["model"] ?? "/dev/null", "--codex", runtime["codex"] ?? "/dev/null",
                             "--provider", provider == .openai ? "openai" : "gateway",
                             "--llm-model", provider == .openai
                                ? (defaults.string(forKey: "model.OpenAI") ?? Endpoints.shared.model("llm", .openai))
                                : (notesController?.model.stringValue ?? Endpoints.shared.model("llm", .gateway)),
                             "--language", defaults.string(forKey: "outputLanguage") ?? "English",
                             "--request-config-stdin"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = environment; process.standardOutput = pipe; process.standardError = pipe; process.standardInput = input
        questionProcess = process; asking = true
        status.stringValue = "Asking about this meeting…"
        refresh()
        let request: [String: Any] = ["credentials": credentials, "fallbackOpenAI": fallback,
            "llmModels": ["gateway": defaults.string(forKey: "model.Gateway") ?? Endpoints.shared.model("llm", .gateway),
                          "openai": defaults.string(forKey: "model.OpenAI") ?? Endpoints.shared.model("llm", .openai)],
            "ask": ["question": question, "transcript": transcript, "minutes": minutes,
                    "transcriptPath": note.transcriptFile ?? ""]]
        let config: Data
        do { config = try JSONSerialization.data(withJSONObject: request) }
        catch { questionProcess = nil; asking = false; refresh(); onRefusal(error.localizedDescription); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try process.run()
                try input.fileHandleForWriting.write(contentsOf: config)
                try input.fileHandleForWriting.close()
            } catch {
                if process.isRunning { process.terminate() }
                try? input.fileHandleForWriting.close()
                DispatchQueue.main.async {
                    self?.questionProcess = nil; self?.asking = false; self?.refresh()
                    onRefusal(error.localizedDescription)
                }
                return
            }
            // Buffer on newlines: a JSON event can arrive in pieces, and a half-read answer event
            // would otherwise look like the endpoint having said nothing.
            var buffer = Data(), answer: [String: Any]?, failure: String?
            while true {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer.prefix(upTo: newline); buffer.removeSubrange(...newline)
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    switch event["event"] as? String {
                    case "complete": answer = event
                    case "error": failure = event["message"] as? String
                    default: break
                    }
                }
            }
            process.waitUntilExit()
            DispatchQueue.main.async {
                self?.questionProcess = nil; self?.asking = false
                // The answer is in the thread and its tally in the footer; "Asking…" must not outlive the request.
                if self?.status.stringValue == "Asking about this meeting…" { self?.status.stringValue = "" }
                self?.refresh()
                if let answer { onAnswer(answer) }
                else { onRefusal(failure ?? "The question could not be answered.") }
            }
        }
    }

    func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "progress": status.stringValue = event["stage"] as? String ?? "Working…"; progress.doubleValue = event["progress"] as? Double ?? 0
        case "complete":
            if let path = event["html"] as? String { minutes = URL(fileURLWithPath: path) }
            if let path = event["text"] as? String { minutesText = URL(fileURLWithPath: path) }
            if let minutesText, let minutes, let id = generationNoteID {
                do { try notesController?.attachMinutes(text: minutesText, html: minutes, transcript: (event["transcript"] as? String).map { URL(fileURLWithPath: $0) }, to: id) }
                catch { showError(error) }
            }
            let engine = (event["engine"] as? String) ?? ""
            status.stringValue = "MoM ready · review owners and dates before sharing" + (engine.contains("fell back") || engine.contains("ran on") ? " · some steps used the OpenAI fallback" : ""); progress.doubleValue = 1
        case "error": pipelineError = event["message"] as? String
        default: break
        }
    }
    @objc func cancelGeneration() {
        if asking {
            questionProcess?.terminate(); questionProcess = nil; asking = false
            status.stringValue = "Question cancelled"; refresh(); return
        }
        guard phase == .generating else { return }
        phase = .cancelling; status.stringValue = "Cancelling · keeping saved progress…"; refresh(); process?.terminate()
    }
    @objc func copyMinutes() {
        guard let minutes else { return }
        let email = minutes.deletingLastPathComponent().appendingPathComponent("MoM.email.html")
        let source = FileManager.default.fileExists(atPath: email.path) ? email : minutes
        guard let document = try? String(contentsOf: source, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(document, forType: .html)
        if let minutesText, let text = try? String(contentsOf: minutesText, encoding: .utf8) { NSPasteboard.general.setString(text, forType: .string) }
        status.stringValue = "MoM copied · paste into your email"
    }
    @objc func showSettings() {
        guard phase == .idle else { return }
        if settingsController == nil { settingsController = SettingsController(app: self) }
        NSApp.setActivationPolicy(.regular)
        settingsController?.showWindow(nil); settingsController?.window?.makeKeyAndOrderFront(nil)
    }
    func enterBackground() {
        window?.orderOut(nil); settingsController?.window?.orderOut(nil); NSApp.setActivationPolicy(.accessory)
    }
    @objc func showNotes() {
        NSApp.setActivationPolicy(.regular)
        notesController?.showWindow(nil); window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func openPermissions() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
    func showError(_ error: Error) {
        let alert = NSAlert(); alert.messageText = "Meet Recorder"; alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if phase != .idle || asking {
            let alert = NSAlert(); alert.messageText = "Finish the current task first"; alert.informativeText = "Use Stop & Save while recording, or Cancel while generating MoM or waiting for an answer."; alert.runModal(); return .terminateCancel
        }
        // Nothing should be left holding a credential after the app is gone.
        process?.terminate(); questionProcess?.terminate()
        process = nil; questionProcess = nil
        if let controller = notesController, !controller.flush() { controller.showWindow(nil); return .terminateCancel }
        return .terminateNow
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.orderOut(nil); return false }
}
