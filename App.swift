import Cocoa
import UniformTypeIdentifiers

private enum Phase { case idle, starting, recording, saving, generating, cancelling }

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    let recorder = Recorder()
    let status = StatusLine(labelWithString: "")
    let clock = NSTextField(labelWithString: "00:00:00")
    let systemMeter = NSLevelIndicator()
    let micMeter = NSLevelIndicator()
    let mic = NSButton(checkboxWithTitle: "Include microphone", target: nil, action: nil)
    let record = FilledButton(title: "Record", target: nil, action: nil)
    let generate = NSButton(title: "Generate MoM", target: nil, action: nil)
    let choose = NSButton(title: "Choose audio…", target: nil, action: nil)
    let copy = Theme.icon("doc.on.doc", "Copy this tab", nil, #selector(NotesController.copyNote))
    let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    var notesStore: NotesStore?
    var notesController: NotesController?
    let settings = Theme.icon("gearshape", "Settings", nil, #selector(AppDelegate.showSettings))
    let progress = ProgressLine()
    fileprivate var phase: Phase = .idle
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
    var syncProcess: Process?
    /// The meeting being compared with its work-stream's board.
    var syncing: String?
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
            let streams = try WorkstreamStore(root: store.root.deletingLastPathComponent().appendingPathComponent("Workstreams"))
            let workspace = NotesController(store: store, streams: streams, app: self); notesController = workspace; window = workspace.window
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

    var hasAudio: Bool { selected.map { FileManager.default.fileExists(atPath: $0.path) } == true }
    func refresh() {
        let idle = phase == .idle && !asking, generating = phase == .generating || phase == .cancelling
        record.title = phase == .recording ? "Stop & Save" : phase == .saving ? "Saving…" : "Record"
        record.isEnabled = idle || phase == .recording; record.bezelColor = phase == .recording ? Theme.color("danger") : Theme.accent
        clock.isHidden = phase != .recording && phase != .starting && phase != .saving
        for control in [mic, settings, choose] { control.isEnabled = idle }
        generate.title = notesController?.current?.mom == nil ? "Generate MoM" : "Regenerate"
        generate.isEnabled = idle && hasAudio; generate.isHidden = generating; progress.isHidden = !generating
        copy.isEnabled = notesController?.current != nil
        cancel.isHidden = !generating && !asking; cancel.isEnabled = phase != .cancelling
        notesController?.arrange()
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
                    guard !Secrets.read(provider.account).isEmpty else { throw RecorderError.message("Add the " + provider.account + " API key in Settings before enabling live translation.") }
                }
                try await recorder.start(includeMic: mic.state == .on)
                started = Date(); phase = .recording; status.stringValue = "Recording. Notes save by themselves"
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
                        status.stringValue = "Recording. Captions arrive about every 8 seconds"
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
                select(url); status.stringValue = captureIssue == nil ? "Recording saved" : "Partial recording saved. " + (captureIssue ?? "")
            } catch { status.stringValue = "Save incomplete, the source audio is kept"; showError(error) }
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
                    self.select(url); self.status.stringValue = "Audio attached"
                } catch { self.showError(error) } }
        }
    }
    @objc func revealRecording() {
        guard let selected else { return }
        guard FileManager.default.fileExists(atPath: selected.path) else {
            refresh()
            showError(RecorderError.message("The recording was moved or removed. Use Choose audio… to select it again."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([selected])
    }
    @objc func generateOrOpen() { runPipeline() }
    func runPipeline() {
        guard !asking, phase == .idle, let audio = selected, let workspace = notesController, workspace.flush(), let note = workspace.current else { return }
        generationNoteID = note.id; minutes = nil; minutesText = nil
        do {
            process = try startPipeline(summaryProvider, audio: audio.path, arguments: [
                "--title", note.title, "--names", note.attendees ?? defaults.string(forKey: "nameAliases") ?? "",
                "--source-language", defaults.string(forKey: "sourceLanguage") ?? "auto", "--asr-provider", afterMeetingASR,
                "--asr-model", defaults.string(forKey: "asrModel") ?? Endpoints.shared.model("asr", .gateway)],
                request: ["notes": note.body, "context": streamContext(note.id),
                          "asrModels": ["gateway": defaults.string(forKey: "asrModel.gateway") ?? Endpoints.shared.model("asr", .gateway),
                                        "openai": defaults.string(forKey: "asrModel.openai") ?? Endpoints.shared.model("asr", .openai)]],
                onEvent: { [weak self] in self?.handle($0) },
                onExit: { [weak self] code, failure in
                    guard let self else { return }
                    let cancelled = self.phase == .cancelling || code == 130
                    self.process = nil; self.phase = .idle; self.refresh()
                    if cancelled { self.status.stringValue = "Cancelled, transcript progress is saved" }
                    else if code != 0 { self.status.stringValue = "Generation stopped, try again to resume"; self.showError(RecorderError.message(failure ?? "MoM generation failed. Check Codex login and available disk space.")) }
                    else if self.minutes == nil { self.showError(RecorderError.message("Generation finished without a MoM file. Retry.")) }
                    else { self.syncStreams() }
                })
        } catch { showError(error); return }
        phase = .generating; progress.doubleValue = 0; status.stringValue = "Starting transcription…"; refresh()
    }
    /// The text model the person picked for a provider, or the one its endpoint is configured with.
    func modelID(_ provider: Provider) -> String {
        let value = defaults.string(forKey: "model." + provider.account) ?? Endpoints.shared.model("llm", provider)
        return provider == .codex ? "" : value.isEmpty && provider == .openai ? "gpt-6.1-terra" : value
    }
    /// One pipeline child. Its request goes in on stdin, one JSON event per line comes back, and both
    /// callbacks arrive on the main queue. Every model call takes this road, so none can skip the
    /// request budget, the provider rules or the fallback consent.
    func startPipeline(_ provider: Provider, audio: String, arguments: [String] = [], request: [String: Any],
                       onEvent: @escaping ([String: Any]) -> Void, onExit: @escaping (Int32, String?) -> Void) throws -> Process {
        guard let python = runtime["python"], FileManager.default.fileExists(atPath: python), let model = runtime["model"],
              let script = Bundle.main.url(forResource: "mom_pipeline", withExtension: "py") else {
            throw RecorderError.message("The MoM runtime is missing. Rebuild the app in its project folder.")
        }
        // The OpenAI fallback is opt-out; both keys are read so the pipeline can switch providers.
        let fallback = defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true
        var credentials: [String: String] = [:]
        for candidate in [Provider.gateway, .openai] where provider == candidate || fallback || arguments.contains(candidate.rawValue.lowercased()) {
            credentials[candidate.account] = Secrets.read(candidate.account)
        }
        let config = try JSONSerialization.data(withJSONObject: request.merging(["credentials": credentials, "dictionary": Terms.text, "fallbackOpenAI": fallback,
            "llmModels": ["gateway": modelID(.gateway), "openai": modelID(.openai)]]) { own, _ in own })
        let process = Process(), output = Pipe(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", script.path, "--audio", audio, "--model", model, "--codex", runtime["codex"] ?? "/dev/null",
                             "--provider", provider.rawValue.lowercased(), "--llm-model", modelID(provider),
                             "--language", defaults.string(forKey: "outputLanguage") ?? "English", "--request-config-stdin"] + arguments
        // Python writing byte code into Contents/Resources after signing breaks the bundle seal, so the child never writes it.
        process.environment = Tool.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { _, new in new }
        process.standardOutput = output; process.standardError = output; process.standardInput = input
        try process.run()
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?, buffer = Data()
            do { try input.fileHandleForWriting.write(contentsOf: config) } catch { failure = error.localizedDescription }
            try? input.fileHandleForWriting.close()
            // Buffer on newlines: a JSON event can arrive in pieces.
            while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer.prefix(upTo: newline); buffer.removeSubrange(...newline)
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    if event["event"] as? String == "error" { failure = event["message"] as? String }
                    DispatchQueue.main.async { onEvent(event) }
                }
            }
            process.waitUntilExit()
            DispatchQueue.main.async { onExit(process.terminationStatus, failure) }
        }
        return process
    }
    /// A small request that reads text only. Codex has no such route, so it goes to the gateway.
    func textRequest(_ request: [String: Any], audio: String?, done: @escaping (Result<[String: Any], Error>) -> Void) throws -> Process {
        var answer: [String: Any]?
        return try startPipeline(summaryProvider == .openai ? .openai : .gateway, audio: audio ?? "/dev/null", request: request,
            onEvent: { if $0["event"] as? String == "complete" { answer = $0 } },
            onExit: { _, failure in done(answer.map(Result.success) ?? .failure(RecorderError.message(failure ?? "The model did not answer."))) })
    }
    func ask(_ question: String, transcript: String, minutes: String, note: MeetingNote,
             onAnswer: @escaping ([String: Any]) -> Void, onRefusal: @escaping (String) -> Void) {
        guard questionProcess == nil else { onRefusal("A question is already on its way."); return }
        do {
            questionProcess = try textRequest(["context": streamContext(note.id), "ask": ["question": question, "transcript": transcript, "minutes": minutes,
                                                                                         "transcriptPath": note.transcriptFile ?? ""]], audio: note.audio) { [weak self] result in
                self?.questionProcess = nil; self?.asking = false
                // The answer is in the thread; "Asking…" must not outlive the request.
                if self?.status.stringValue == "Asking about this meeting…" { self?.status.stringValue = "" }
                self?.refresh()
                switch result { case .success(let answer): onAnswer(answer); case .failure(let error): onRefusal(error.localizedDescription) }
            }
        } catch { onRefusal(error.localizedDescription); return }
        asking = true; status.stringValue = "Asking about this meeting…"; refresh()
    }

    // MARK: Work-streams and agents

    /// The name the board's Mine filter looks for.
    var myName: String {
        [defaults.string(forKey: "myName"), defaults.string(forKey: "nameAliases")?.components(separatedBy: ",").first, "Model"]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }!
    }
    func streamContext(_ noteID: String) -> String { String((notesController?.streams.stream(for: noteID)?.context ?? "").prefix(20_000)) }
    /// Puts a meeting in a work-stream, or in none, and compares its actions with the board there.
    func track(_ noteID: String, in stream: Workstream?) {
        do { try notesController?.streams.track(noteID, in: stream?.id) } catch { showError(error); return }
        syncStreams()
    }
    /// Compares the oldest tracked meeting whose minutes the board has not seen, then the next. A stream
    /// with proposals waiting is skipped: work the person has not accepted yet cannot be recognised, so
    /// matching ahead of them would bring the same work in twice.
    func syncStreams() {
        guard syncing == nil, let workspace = notesController else { return }
        let store = workspace.streams
        func date(_ note: MeetingNote) -> Date { note.audioStart ?? note.created }
        let next = store.streams.flatMap { stream in
            stream.meetings.compactMap { id -> (stream: Workstream, note: MeetingNote, file: URL)? in
                guard let note = workspace.store.notes.first(where: { $0.id == id }), let file = ActionBoardLoader.minutesFile(for: note),
                      stream.synced[id] != file.path, stream.pending.allSatisfy({ $0.source.noteID == id }), FileManager.default.fileExists(atPath: file.path) else { return nil }
                return (stream, note, file)
            }
        }.min { date($0.note) < date($1.note) }
        guard let next else { return }
        let minutes = (try? JSONSerialization.jsonObject(with: Data(contentsOf: next.file))) as? [String: Any] ?? [:]
        let actions = minutes["actions"] as? [[String: Any]] ?? [], source = Card.Source(noteID: next.note.id, date: date(next.note), evidence: "")
        let finish = { [weak self] (reply: [String: Any]?) in
            self?.syncProcess = nil; self?.syncing = nil
            do {
                try store.edit(next.stream.id) { stream in
                    guard stream.meetings.contains(next.note.id) else { return }
                    stream.propose(actions, from: source, reply: reply); stream.synced[next.note.id] = next.file.path
                }
                workspace.board.rebuild(); self?.syncStreams()
            } catch { workspace.board.say("Could not save. " + error.localizedDescription, failed: true) }
        }
        let cards = next.stream.matchable
        if cards.isEmpty && actions.allSatisfy({ ($0["title"] as? String)?.isEmpty == false }) { finish([:]); return }
        syncing = next.note.title
        do {
            syncProcess = try textRequest(["match": [
                "actions": actions.map { $0.filter { ["owner", "title", "deliverable", "target"].contains($0.key) } },
                "meeting": ["title": next.note.title, "summary": minutes["summary"] ?? [], "decisions": minutes["decisions"] ?? []],
                "cards": cards.map { ["id": $0.id, "title": $0.title, "detail": $0.detail, "owner": $0.owner ?? "", "state": $0.column.title] }]], audio: nil) { finish(try? $0.get()) }
        } catch { finish(nil) }
        workspace.board.rebuild()
    }

    func askInAgent(noteID: String) {
        guard notesController?.flush() == true, let store = notesStore, let note = store.notes.first(where: { $0.id == noteID }) else { return }
        openAgent(note.title, [("Minutes", note.mom ?? ""), ("Notes", note.body), ("Transcript", timed(note)), ("Work-stream", streamContext(noteID))])
    }
    func askInAgent(stream: Workstream) {
        let meetings = stream.meetings.compactMap { id in notesStore?.notes.first { $0.id == id } }.sorted { $0.created > $1.created }
        openAgent(stream.name, [("Board", stream.context)] + meetings.flatMap { note in
            let name = (note.audioStart ?? note.created).formatted(.iso8601.year().month().day()) + " " + note.title
            return [(name + " minutes", note.mom ?? ""), (name + " transcript", timed(note))]
        })
    }
    private func timed(_ note: MeetingNote) -> String {
        let segments = notesStore?.transcriptSegments(note) ?? []
        return segments.isEmpty ? notesStore?.transcriptText(note) ?? "" : segments.map { "[\(Media.length(max(1, $0.start)))] \($0.text)" }.joined(separator: "\n")
    }
    private func openAgent(_ subject: String, _ files: [(name: String, text: String)]) {
        Task { @MainActor in
            do { try Agent.write(subject, files); try await Agent.open() } catch { showError(error) }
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
            status.stringValue = "Minutes ready. Check owners and dates before sharing" + (engine.contains("fell back") || engine.contains("ran on") ? ". Some steps used OpenAI" : ""); progress.doubleValue = 1
        default: break
        }
    }
    @objc func cancelGeneration() {
        if asking {
            questionProcess?.terminate(); questionProcess = nil; asking = false
            status.stringValue = "Question cancelled"; refresh(); return
        }
        guard phase == .generating else { return }
        phase = .cancelling; status.stringValue = "Cancelling, saved progress is kept"; refresh(); process?.terminate()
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
        for child in [process, questionProcess, syncProcess] where child?.isRunning == true { child?.terminate() }
        if let controller = notesController, !controller.flush() { controller.showWindow(nil); return .terminateCancel }
        return .terminateNow
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.orderOut(nil); return false }
}
