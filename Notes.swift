import Cocoa
import CryptoKit

struct MeetingNote: Codable {
    var id: String
    var title: String
    var body: String
    var created: Date
    var updated: Date
    var sourceText: String?
    var audio: String?
    var sourceHTML: String?
    var mom: String?
    var transcript: String?
    var translation: String?
    var transcriptFile: String?
    var attendees: String?
    var liveEntries: [LiveEntry]?
    // When the meeting started and how long it ran belong to the recording, not to a later edit,
    // so they are read once where the audio is attached instead of probed every time a row draws.
    var audioStart: Date?
    var audioDuration: Double?
}

final class NotesStore {
    let root: URL
    private(set) var notes: [MeetingNote] = []
    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Meet Recorder/Notes")) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for url in urls where url.pathExtension == "json" {
            // Never silently skip a damaged note and overwrite it later.
            var note = try JSONDecoder().decode(MeetingNote.self, from: Data(contentsOf: url))
            if note.sourceText != nil && note.mom == nil {
                let backup = root.appendingPathComponent("Legacy-2.1")
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
                let original = backup.appendingPathComponent(url.lastPathComponent)
                if !FileManager.default.fileExists(atPath: original.path) { try FileManager.default.copyItem(at: url, to: original) }
                note.mom = note.body; note.body = ""
                try JSONEncoder().encode(note).write(to: url, options: .atomic)
            }
            notes.append(note)
        }
        sort()
    }
    private var transcriptCache: [String: (Date, String)] = [:]
    /// The transcript, wherever it happens to live. Records imported from disk hold only a path, and
    /// a path cannot be searched or asked about, so every read goes through here rather than
    /// `note.transcript`. Reading is cached on the file's date because search runs per keystroke.
    func transcriptText(_ note: MeetingNote) -> String? {
        // The file beside the audio is the source. An inline copy is only a fallback for a record
        // whose file has gone, and is never preferred, so text copied in before a regeneration cannot
        // outlive it in search, the Transcript tab or an answer.
        guard let path = note.transcriptFile else { return note.transcript }
        let url = URL(fileURLWithPath: path)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if let cached = transcriptCache[path], cached.0 == modified { return cached.1 }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        transcriptCache[path] = (modified, text)
        return text
    }
    private func sort() { notes.sort { $0.updated > $1.updated } }
    func save(_ note: MeetingNote) throws {
        let data = try JSONEncoder().encode(note)
        try data.write(to: root.appendingPathComponent(note.id + ".json"), options: .atomic)
        if let index = notes.firstIndex(where: { $0.id == note.id }) { notes[index] = note }
        else { notes.append(note) }
        sort()
    }
    @discardableResult func importMinutes(_ text: URL, audio: URL? = nil) throws -> String {
        let canonical = text.standardizedFileURL.resolvingSymlinksInPath()
        let id = SHA256.hash(data: Data(canonical.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = canonical.deletingLastPathComponent()
        // A second Minutes version is a newer answer about the same meeting, not a second meeting.
        // Keying on the minutes path instead gave every regeneration its own record, which buried
        // the older one and left near-identical rows; the list dedupe only hides the extra rows.
        if let recording = audio, let existing = notes.first(where: { NotesStore.sameRecording($0.audio, recording) }) {
            let arrival = (try? canonical.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let previous = existing.sourceText.flatMap { source in
                try? URL(fileURLWithPath: source).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            } ?? .distantPast
            guard arrival > previous else { return existing.id }
            var refreshed = existing                     // the newer minutes win, the record survives
            refreshed.mom = try? String(contentsOf: canonical, encoding: .utf8)
            refreshed.sourceText = canonical.path
            refreshed.sourceHTML = folder.appendingPathComponent("MoM.html").path
            refreshed.updated = arrival
            try save(refreshed)
            return existing.id
        }
        if notes.contains(where: { $0.id == id }) { return id }
        let metadata = (try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("MoM.json")))) as? [String: Any]
        let body = try String(contentsOf: canonical, encoding: .utf8)
        let created = (try? canonical.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let title = metadata?["title"] as? String ?? body.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? "Meeting minutes"
        let note = MeetingNote(id: id, title: title, body: "", created: created, updated: created,
                               sourceText: canonical.path, audio: audio?.path ?? metadata?["source"] as? String,
                               sourceHTML: folder.appendingPathComponent("MoM.html").path, mom: body)
        try save(note)
        return id
    }
    func importHistory(from recordings: URL) throws {
        guard FileManager.default.fileExists(atPath: recordings.path) else { return }
        for meeting in try FileManager.default.contentsOfDirectory(at: recordings, includingPropertiesForKeys: nil) {
            let minutes = meeting.appendingPathComponent("Minutes")
            guard FileManager.default.fileExists(atPath: minutes.path) else { continue }
            for version in try FileManager.default.contentsOfDirectory(at: minutes, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                let text = version.appendingPathComponent("MoM.txt")
                if FileManager.default.fileExists(atPath: text.path) {
                    let id = try importMinutes(text, audio: meeting.appendingPathComponent("meeting.m4a"))
                    let latest = minutes.appendingPathComponent("latest.json")
                    if let data = try? Data(contentsOf: latest), let entry = try? JSONDecoder().decode([String: String].self, from: data),
                       let path = entry["transcript"], FileManager.default.fileExists(atPath: path),
                       var note = notes.first(where: { $0.id == id }), note.transcriptFile == nil {
                        note.transcriptFile = path; try save(note)
                    }
                }
            }
        }
    }
    /// Two paths name the same recording when they resolve to the same file, so a note attached
    /// before and after a move still counts as one meeting.
    static func sameRecording(_ stored: String?, _ url: URL) -> Bool {
        guard let stored else { return false }
        return URL(fileURLWithPath: stored).standardizedFileURL.resolvingSymlinksInPath().path
            == url.standardizedFileURL.resolvingSymlinksInPath().path
    }
    @discardableResult func newNote() throws -> String {
        let note = MeetingNote(id: UUID().uuidString, title: "New meeting", body: "", created: Date(), updated: Date())
        try save(note); return note.id
    }
}


func notesSelfTest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-notes-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("MoM.txt"); try "Meeting source\nAction: review".write(to: source, atomically: true, encoding: .utf8)
    let store = try NotesStore(root: root.appendingPathComponent("notes"))
    let id = try store.importMinutes(source)
    var edited = store.notes[0]; edited.title = "Edited title"; edited.body = "User changes"; try store.save(edited)
    try store.importMinutes(source)
    let reopened = try NotesStore(root: store.root)
    guard reopened.notes.count == 1, reopened.notes[0].id == id, reopened.notes[0].body == "User changes",
          try String(contentsOf: source, encoding: .utf8) == "Meeting source\nAction: review" else { throw RecorderError.message("Notes persistence/import failed") }
    _ = try reopened.newNote()
    guard try NotesStore(root: store.root).notes.count == 2 else { throw RecorderError.message("New note was not saved") }
    print("PASS: imported once, persisted edits across reopening, retained original, saved standalone note")
}

/// Regenerating minutes must not create a second meeting, and re-importing at every launch must not
/// either. Runs over a throwaway fixture so nothing near the real note store is touched.
func importIdempotenceSelfTest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-import-idempotence-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let recordings = root.appendingPathComponent("Recordings")
    let transcript = recordings.appendingPathComponent("Meeting-A/Minutes/transcript.txt")
    try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "[00:00] speaker one · the transcript lives only beside the audio".write(to: transcript, atomically: true, encoding: .utf8)
    // Two recordings, the first regenerated once, so three Minutes versions across two meetings.
    for (meeting, versions) in [("Meeting-A", ["first pass", "second pass"]), ("Meeting-B", ["only pass"])] {
        let folder = recordings.appendingPathComponent(meeting)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: folder.appendingPathComponent("meeting.m4a"))
        for (index, text) in versions.enumerated() {
            let version = folder.appendingPathComponent("Minutes/2026-01-0\(index + 1)")
            try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
            let file = version.appendingPathComponent("MoM.txt")
            try "Minutes \(text)".write(to: file, atomically: true, encoding: .utf8)
            // Explicit dates, because the fixture is written inside one second.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_767_229_200 + Double(index) * 3600)], ofItemAtPath: file.path)
        }
        try JSONEncoder().encode(["transcript": transcript.path]).write(to: folder.appendingPathComponent("Minutes/latest.json"))
    }
    let store = try NotesStore(root: root.appendingPathComponent("Notes"))
    try store.importHistory(from: recordings)
    let afterFirst = store.notes.count
    try store.importHistory(from: recordings)   // App.swift re-imports historical minutes on every launch
    let afterSecond = store.notes.count
    let regenerated = store.notes.first { $0.audio?.contains("Meeting-A") == true }
    let heldAsPath = store.notes.first { $0.transcriptFile != nil && $0.transcript == nil }
    guard afterFirst == 2, afterSecond == 2 else { throw RecorderError.message("\(afterSecond) records for 2 recordings, one meeting per recording failed") }
    guard store.notes.filter { $0.audio?.contains("Meeting-A") == true }.count == 1 else { throw RecorderError.message("A regenerated meeting kept two records") }
    guard regenerated?.mom?.contains("second pass") == true else { throw RecorderError.message("The newest Minutes version did not win") }
    guard let heldAsPath, store.transcriptText(heldAsPath)?.contains("transcript lives only beside the audio") == true else { throw RecorderError.message("A transcript held only as a path could not be read") }
    print("PASS: 2 recordings stayed 2 records across re-import, the newest minutes won, a path-only transcript was readable")
}

extension NotesStore {
    /// Where each stretch of the meeting's transcript happened. transcript.txt carries no markers,
    /// so the anchors come from the segment json beside it, and without them a citation can only say
    /// that there are no timestamps available.
    func transcriptSegments(_ note: MeetingNote) -> [MeetingQnA.Segment] {
        guard let path = note.transcriptFile else { return [] }
        let json = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("transcript.json")
        return MeetingQnA.segments(from: try? Data(contentsOf: json))
    }
    func transcriptAnchorKind(_ note: MeetingNote) -> String {
        guard note.transcriptFile != nil else { return note.transcript == nil ? "none" : "text" }
        return transcriptSegments(note).isEmpty ? "text" : "json"
    }
}

extension Provider {
    /// The endpoint as a person knows it: the gateway by its host, the others by name.
    var label: String {
        guard self == .gateway, let host = base.flatMap(URL.init(string:))?.host else { return rawValue }
        let first = String(host.prefix { $0 != "." }); return Int(first) == nil ? first : host
    }
}

final class NotesController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSSearchFieldDelegate, NSWindowDelegate, NSToolbarDelegate {
    let store: NotesStore
    let streams: WorkstreamStore
    let board: BoardView
    weak var app: AppDelegate?
    let mode = NSSegmentedControl(labels: ["Meetings", "Board"], trackingMode: .selectOne, target: nil, action: #selector(modeChanged))
    let toolbarControls = Theme.stack([])
    let optionsButton = Theme.icon("slider.horizontal.3", "Recording options", nil, #selector(showOptions))
    let options = NSPopover()
    let live = NSButton(checkboxWithTitle: "Translate while recording", target: nil, action: #selector(optionsChanged))
    let liveProvider = NSPopUpButton()
    let targetLanguage = NSPopUpButton()
    let privacy = Theme.label("", size: 12, color: Theme.muted, lines: 0)
    let sidebar = SurfaceView("sidebar")
    let page = NSView()
    let search = NSSearchField()
    let newButton = Theme.icon("square.and.pencil", "New meeting", nil, #selector(addNote))
    let table = NSTableView()
    let detail = Theme.stack([], vertical: true, spacing: 12)
    let titleField = NSTextField()
    let meta = Theme.label("", size: 12, color: Theme.muted)
    let attendees = NSTextField()
    let trackMenu = Theme.menu("Work-stream")
    let tabs = QuietTabs(labels: ["Notes", "Transcript", "MoM", "Ask"], trackingMode: .selectOne, target: nil, action: #selector(tabChanged))
    let agentButton = NSButton(title: "", target: nil, action: #selector(askInAgent))
    let moreButton = Theme.icon("ellipsis", "Meeting files", nil, #selector(showFilesMenu))
    let emptyTitle = Theme.label("", size: 16, role: "display")
    let emptyHint = Theme.label("", color: Theme.muted)
    let emptyState = Theme.stack([], vertical: true)
    let suggestions = Theme.stack(AskChat.suggestions.map { NSButton(title: $0, target: nil, action: #selector(askSuggestion(_:))) }, vertical: true)
    let modelPicker = Theme.menu("Model for minutes and answers")
    /// Holds what writes the minutes: the model, Generate, and progress in the same place.
    let momBar = Theme.stack([])
    let editor = NSTextView()
    lazy var contentScroll = Theme.scroll(editor)
    let askField = NSTextField()
    let askButton = NSButton(title: "Ask", target: nil, action: #selector(askForQuestion))
    lazy var askRow = Theme.stack([askField, askButton])
    lazy var askBar = SurfaceView("panel", radius: 10, holding: askRow, insets: NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 10))
    var askTurns: [AskTurn] = []
    var askSegments: [MeetingQnA.Segment] = []
    var askAnchors = "text"
    /// The words the question was actually answered from. A transcript with no segment file has no
    /// windows, but its claims still have to be checkable against something.
    var askTranscript = ""
    var askNoteID: String?
    /// Answers are views, not text, so they have their own canvas in the document scroll view.
    let askCanvas = FlippedBoardCanvas()
    let askStack = Theme.stack([], vertical: true, spacing: 16)
    /// Turns whose evidence the person opened.
    var askExpanded = Set<Int>()
    var askLaidOutWidth: CGFloat = 0
    var askFocus: NSKeyValueObservation?
    var filtered: [MeetingNote] = []
    var currentID: String?
    var pendingSave: Timer?
    var dirty = false
    var loading = false
    var activeTab = 0
    var renderedPrefix = ""
    var current: MeetingNote? { store.notes.first { $0.id == currentID } }

    init(store: NotesStore, streams: WorkstreamStore, app: AppDelegate) {
        self.store = store; self.streams = streams; self.app = app
        board = BoardView(streams: streams, notes: store, app: app)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Meet Recorder"; window.minSize = NSSize(width: 960, height: 560)
        window.appearance = NSAppearance(named: .darkAqua); window.backgroundColor = Theme.color("sidebar")
        window.isReleasedWhenClosed = false; window.delegate = self; window.titlebarAppearsTransparent = true
        window.setFrameAutosaveName("MeetingWorkspace4")
        for control in [mode, live, liveProvider, targetLanguage, tabs, agentButton, askField, askButton] as [NSControl] { control.target = self; control.font = Theme.font("body", size: 12) }

        // Toolbar
        app.clock.font = Theme.font("mono", size: 12); app.clock.textColor = Theme.ink
        app.record.target = app; app.record.action = #selector(AppDelegate.toggleRecord)
        app.record.widthAnchor.constraint(equalToConstant: 104).isActive = true
        toolbarControls.setViews([app.clock, optionsButton, app.record, app.settings], in: .leading)
        mode.selectedSegment = 0
        let toolbar = NSToolbar(identifier: "Workspace"); toolbar.delegate = self; toolbar.displayMode = .iconOnly
        window.titleVisibility = .hidden; window.toolbarStyle = .unified; window.toolbar = toolbar

        // Recording options
        app.mic.state = .on; app.mic.font = Theme.font("body", size: 12)
        for meter in [app.systemMeter, app.micMeter] {
            meter.levelIndicatorStyle = .continuousCapacity; meter.maxValue = 1; meter.warningValue = 0.85; meter.criticalValue = 0.98; meter.fillColor = Theme.accent
            meter.widthAnchor.constraint(equalToConstant: 180).isActive = true
        }
        live.state = app.defaults.bool(forKey: "liveEnabled") ? .on : .off
        liveProvider.addItems(withTitles: ["OpenAI, real time", Provider.gateway.label + ", every 8 seconds"]); liveProvider.selectItem(at: app.defaults.string(forKey: "liveProvider") == "gateway" ? 1 : 0)
        targetLanguage.addItems(withTitles: ["Thai", "English"]); targetLanguage.selectItem(at: app.defaults.string(forKey: "translationTarget") == "en" ? 1 : 0)
        for menu in [liveProvider, targetLanguage] { menu.action = #selector(optionsChanged) }
        privacy.preferredMaxLayoutWidth = 280
        func caption(_ text: String) -> NSTextField { let label = Theme.label(text, size: 12, color: Theme.muted); label.setContentCompressionResistancePriority(.required, for: .horizontal); return label }
        let form = NSGridView(views: [[caption("System audio"), app.systemMeter], [caption("Microphone"), app.micMeter], [NSGridCell.emptyContentView, app.mic],
                                      [NSGridCell.emptyContentView, live], [caption("Translate with"), liveProvider], [caption("Into"), targetLanguage]])
        form.yPlacement = .center; form.column(at: 0).xPlacement = .trailing; form.row(at: 3).topPadding = 8
        let content = Theme.stack([form, privacy], vertical: true, spacing: 16)
        options.contentViewController = NSViewController(); options.contentViewController?.view = NSView(); options.behavior = .transient
        Theme.pin(content, in: options.contentViewController!.view, insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))

        // Sidebar
        search.placeholderString = "Search"; search.delegate = self; search.font = Theme.font("body", size: 12)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("note"))); table.headerView = nil; table.rowHeight = 46; table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 2); table.dataSource = self; table.delegate = self; table.backgroundColor = .clear; table.setAccessibilityLabel("Meetings")
        let list = Theme.scroll(table), find = Theme.stack([search, newButton], spacing: 4), column = Theme.stack([find, list], vertical: true, spacing: 10)
        Theme.pin(column, in: sidebar, insets: NSEdgeInsets(top: 8, left: 12, bottom: 0, right: 12))
        for view in [find, list] { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }

        // Document header
        for (field, font, size, placeholder) in [(titleField, "display", Theme.number("text-title"), "Meeting title"), (attendees, "body", 12, "Add attendees")] {
            field.font = Theme.font(font, size: size); field.placeholderString = placeholder; field.setAccessibilityLabel(placeholder); field.delegate = self
            field.textColor = Theme.ink; field.isBordered = false; field.drawsBackground = false; field.lineBreakMode = .byTruncatingTail; field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        attendees.textColor = Theme.muted; attendees.setContentHuggingPriority(.init(1), for: .horizontal); meta.setContentCompressionResistancePriority(.required, for: .horizontal)
        Theme.quiet(agentButton); trackMenu.isBordered = false; trackMenu.contentTintColor = Theme.muted; trackMenu.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        tabs.selectedSegment = 0; tabs.fit()
        let metaRow = Theme.stack([meta, attendees, trackMenu], spacing: 16), tabRow = Theme.stack([tabs, NSView(), agentButton, app.copy, moreButton], spacing: 4)
        let rule = SurfaceView("rule"); rule.heightAnchor.constraint(equalToConstant: 1).isActive = true

        // Document
        Theme.button(app.generate); app.generate.target = app; app.generate.action = #selector(AppDelegate.generateOrOpen)
        Theme.button(app.cancel); app.cancel.target = app; app.cancel.action = #selector(AppDelegate.cancelGeneration)
        Theme.button(app.choose); app.choose.target = app; app.choose.action = #selector(AppDelegate.chooseRecording)
        app.progress.isIndeterminate = false; app.progress.maxValue = 1; app.progress.widthAnchor.constraint(equalToConstant: 140).isActive = true
        app.status.font = Theme.font("body", size: 12); app.status.textColor = Theme.muted; app.status.lineBreakMode = .byTruncatingTail; app.status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modelPicker.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        momBar.setViews([modelPicker, app.generate, app.progress, app.cancel], in: .leading)
        for case let button as NSButton in suggestions.arrangedSubviews { button.target = self; Theme.button(button) }
        emptyState.setViews([emptyTitle, emptyHint, app.choose, suggestions], in: .leading); emptyState.edgeInsets.top = 16; emptyState.setCustomSpacing(16, after: emptyHint)
        editor.isRichText = false; editor.textContainerInset = NSSize(width: 0, height: 8); editor.textContainer?.lineFragmentPadding = 0
        editor.drawsBackground = false; editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false; editor.insertionPointColor = Theme.accent
        editor.isVerticallyResizable = true; editor.autoresizingMask = [.width]; editor.allowsUndo = true; editor.delegate = self
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        askField.placeholderString = "Ask about this meeting"; askField.font = Theme.font("body", size: 14); askField.setAccessibilityLabel("Question about this meeting")
        askField.isBordered = false; askField.drawsBackground = false; askField.focusRingType = .none; askField.setContentHuggingPriority(.init(1), for: .horizontal); askField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        askBar.layer?.borderWidth = 1
        askFocus = window.observe(\.firstResponder, options: .initial) { [weak self] _, _ in
            self?.askBar.layer?.borderColor = Theme.color(self?.askField.currentEditor() == nil ? "rule" : "focus").cgColor
        }
        askStack.edgeInsets = NSEdgeInsets(top: 12, left: 0, bottom: 16, right: 0)
        askCanvas.addSubview(askStack); askCanvas.autoresizingMask = [.width]
        // Not pinned at the trailing edge: the rows have a fixed width, which would keep the window from shrinking.
        NSLayoutConstraint.activate([askStack.leadingAnchor.constraint(equalTo: askCanvas.leadingAnchor), askStack.topAnchor.constraint(equalTo: askCanvas.topAnchor)])
        // Every label in the thread is measured for one width, so a resize redraws the thread.
        contentScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: contentScroll.contentView, queue: .main) { [weak self] _ in
            guard let self, self.contentScroll.documentView === self.askCanvas, abs(self.contentScroll.contentSize.width - self.askLaidOutWidth) > 1 else { return }
            self.rebuildAsk(scrollToEnd: false)
        }

        // Window: the page holds one readable column, centred
        let root = SurfaceView("paper"); window.contentView = root
        for view in [sidebar, page, board] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        page.addSubview(detail); detail.setViews([titleField, metaRow, tabRow, rule, emptyState, momBar, contentScroll, askBar, app.status], in: .leading)
        detail.setCustomSpacing(4, after: titleField); detail.setCustomSpacing(8, after: metaRow); detail.setCustomSpacing(0, after: tabRow)
        for view in [titleField, metaRow, tabRow, rule, contentScroll, askBar] { view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true }
        // Below the priority at which a constraint would widen the window instead.
        let measure = detail.widthAnchor.constraint(equalToConstant: 800); measure.priority = .init(480)
        for view in [sidebar, page, board] {
            NSLayoutConstraint.activate([view.topAnchor.constraint(equalTo: root.topAnchor), view.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor), sidebar.widthAnchor.constraint(equalToConstant: 230),
            page.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor), page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            board.leadingAnchor.constraint(equalTo: root.leadingAnchor), board.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            measure, detail.centerXAnchor.constraint(equalTo: page.centerXAnchor), detail.leadingAnchor.constraint(greaterThanOrEqualTo: page.leadingAnchor, constant: 24),
            detail.topAnchor.constraint(equalTo: page.topAnchor, constant: 20), detail.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -12)
        ])
        board.onOpenMeeting = { [weak self] id in self?.search.stringValue = ""; self?.showBoard(false); self?.reload(select: id) }
        window.center(); showBoard(false); reload(select: app.defaults.string(forKey: "lastNoteID"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("mode"), .flexibleSpace, .init("controls")] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id); item.view = id.rawValue == "mode" ? mode : toolbarControls; item.isBordered = false
        return item
    }
    @objc func modeChanged() { showBoard(mode.selectedSegment == 1) }
    func showBoard(_ on: Bool) {
        let on = on && flush()
        mode.selectedSegment = on ? 1 : 0; board.isHidden = !on; sidebar.isHidden = on; page.isHidden = on
        if on { board.activate() } else { arrange() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MeetingRow() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let note = filtered[row], length = Theme.label(Media.length(note.audioDuration), size: 11, color: Theme.muted)
        length.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = Theme.stack([Theme.label(Theme.date(note), size: 11, color: Theme.muted), NSView(), length])
        let cell = Theme.stack([Theme.label(note.title, role: "display"), line], vertical: true, spacing: 1), row = NSView()
        Theme.pin(cell, in: row, insets: NSEdgeInsets(top: 3, left: 8, bottom: 5, right: 8)); line.widthAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
        return row
    }
    func reload(select id: String? = nil) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        let unique = store.notes.sorted { $0.created > $1.created }.filter { seen.insert($0.audio ?? $0.id).inserted }
        filtered = unique.sorted { $0.updated > $1.updated }.filter { query.isEmpty || ($0.title + "\n" + $0.body + "\n" + ($0.mom ?? "") + "\n" + (store.transcriptText($0) ?? "")).localizedCaseInsensitiveContains(query) }
        loading = true; table.reloadData()
        let index = filtered.firstIndex(where: { $0.id == (id ?? currentID) }) ?? (filtered.isEmpty ? nil : 0)
        if let index { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false); table.scrollRowToVisible(index) } else { table.deselectAll(nil) }
        loading = false; loadSelection()
    }
    func loadSelection() {
        loading = true
        let note = filtered.indices.contains(table.selectedRow) ? filtered[table.selectedRow] : nil
        currentID = note?.id; app?.defaults.set(currentID, forKey: "lastNoteID")
        titleField.stringValue = note?.title ?? ""; attendees.stringValue = note?.attendees ?? app?.defaults.string(forKey: "nameAliases") ?? ""
        meta.stringValue = note.map { [Theme.date($0), Media.length($0.audioDuration)].filter { !$0.isEmpty }.joined(separator: "    ") } ?? ""
        if currentID != askNoteID { askTurns = []; askExpanded = []; askNoteID = currentID; askSegments = []; askAnchors = note.map(store.transcriptAnchorKind) ?? "text" }
        if let audio = note?.audio { app?.select(URL(fileURLWithPath: audio)) } else { app?.selected = nil; app?.minutes = nil; app?.minutesText = nil; app?.refresh() }
        renderBody(); editor.undoManager?.removeAllActions(); dirty = false
        loading = false
    }
    func renderBody() {
        let note = current, formatted: FormattedDocument
        switch activeTab {
        case 0: formatted = DocumentFormatter.plain(note?.body ?? "")
        case 1: formatted = DocumentFormatter.transcript(note.flatMap(store.transcriptText) ?? "", translation: note?.translation ?? "")
        case 2: formatted = DocumentFormatter.minutes(note?.mom ?? "", title: note?.title ?? "")
        default: formatted = DocumentFormatter.plain("")
        }
        renderedPrefix = formatted.prefix
        editor.textStorage?.setAttributedString(formatted.text); editor.typingAttributes = DocumentFormatter.base
        editor.isEditable = note != nil && (activeTab == 0 || (activeTab == 2 && note?.mom != nil))
        editor.setAccessibilityLabel(["Meeting notes", "Meeting transcript", "Meeting minutes", ""][activeTab])
        arrange()
        if contentScroll.documentView === askCanvas { rebuildAsk() }
        if !askBar.isHidden { window?.makeFirstResponder(askField) }
    }
    /// Shows each control where the open tab, the meeting and the work in progress call for it. One
    /// function reads all of that state, so no two controls can disagree about it.
    func arrange() {
        guard let app else { return }
        let note = current, generating = !app.progress.isHidden, recording = !app.clock.isHidden, busy = app.isBusy || app.asking
        let transcript = note.flatMap(store.transcriptText) ?? "", chat = activeTab == 3 && !transcript.isEmpty
        let blank = note == nil || [false, transcript.isEmpty && (note?.translation ?? "").isEmpty, note?.mom == nil, !chat || askTurns.isEmpty][activeTab]
        for view in detail.arrangedSubviews.prefix(4) { view.isHidden = note == nil }
        emptyState.isHidden = !blank; askBar.isHidden = !chat; refreshModelChoices()
        emptyTitle.stringValue = note == nil ? (search.stringValue.isEmpty ? "No meetings yet" : "No matching meetings")
            : chat ? "Ask this meeting" : generating ? "Writing the minutes" : ["", "No transcript yet", "No minutes yet", "Nothing to ask yet"][activeTab]
        emptyHint.stringValue = note == nil ? (search.stringValue.isEmpty ? "Press Record, or start one with the pencil." : "Search covers titles, notes, minutes and transcripts.")
            : chat ? "Every claim in an answer is checked against the transcript." : recording ? "Available after you stop the recording."
            : generating ? modelPicker.title + " writes them once the recording is transcribed."
            : app.hasAudio ? "The recording is transcribed first, then the model below writes the minutes." : "Record or choose audio first."
        app.choose.isHidden = note == nil || chat || app.hasAudio || recording
        suggestions.isHidden = !chat || app.asking
        momBar.isHidden = !generating && (chat || !app.hasAudio || (note?.mom != nil && activeTab != 2 && !blank))
        let document = chat && !blank ? askCanvas : editor
        if contentScroll.documentView !== document { contentScroll.documentView = document }

        for control in [search, newButton, live, modelPicker, trackMenu] as [NSControl] { control.isEnabled = !busy }
        liveProvider.isEnabled = live.state == .on && !busy; targetLanguage.isEnabled = liveProvider.isEnabled
        let waiting = askTurns.contains { $0.pending }
        askField.isEnabled = !busy && !waiting; askButton.isEnabled = askField.isEnabled; askButton.isHidden = app.asking
        func place(_ view: NSView, in stack: NSStackView, at index: Int) { if view.superview !== stack { stack.insertArrangedSubview(view, at: min(index, stack.arrangedSubviews.count)) } }
        place(modelPicker, in: chat ? askRow : momBar, at: chat ? 1 : 0)
        place(app.status, in: generating ? momBar : detail, at: generating ? 3 : 8)
        place(app.cancel, in: app.asking ? askRow : momBar, at: 9)
        app.status.isHidden = app.asking || app.status.stringValue.isEmpty
        agentButton.title = Agent.buttonTitle
        refreshTrack(); updatePrivacy(); countWaiting()
    }
    /// A message about something the person just did; it leaves by itself.
    func say(_ text: String) {
        app?.status.stringValue = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak app] in if app?.status.stringValue == text { app?.status.stringValue = "" } }
    }

    /// Proposals wait on the board, so the switch says how many.
    func countWaiting() {
        let waiting = streams.streams.reduce(0) { $0 + $1.pending.count }
        mode.setLabel(waiting == 0 ? "Board" : "Board (\(waiting))", forSegment: 1)
    }
    func refreshTrack() {
        let tracked = currentID.flatMap(streams.stream(for:)), menu = NSMenu()
        menu.addItem(withTitle: tracked?.name ?? "Track", action: nil, keyEquivalent: "")
        for stream in streams.streams {
            let item = menu.addItem(withTitle: stream.name, action: #selector(chooseStream(_:)), keyEquivalent: "")
            item.representedObject = stream; item.state = stream.id == tracked?.id ? .on : .off
        }
        if !streams.streams.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "New work-stream…", action: #selector(newStream), keyEquivalent: "")
        if tracked != nil { menu.addItem(withTitle: "Stop tracking", action: #selector(chooseStream(_:)), keyEquivalent: "") }
        for item in menu.items { item.target = self }
        trackMenu.menu = menu; trackMenu.toolTip = tracked == nil ? "Follow this meeting's actions on the board" : "Work-stream"
    }
    @objc func chooseStream(_ sender: NSMenuItem) {
        guard let id = currentID, flush() else { return }
        app?.track(id, in: sender.representedObject as? Workstream); refreshTrack()
    }
    @objc func newStream() {
        Theme.prompt("New work-stream", "This meeting's actions go to its board.", button: "Create", in: window) { [weak self] name in
            guard let self, let id = self.currentID, self.flush() else { return }
            do { self.app?.track(id, in: try self.streams.create(name)); self.refreshTrack() } catch { self.app?.showError(error) }
        }
    }
    @objc func askInAgent() { if let id = currentID, flush() { app?.askInAgent(noteID: id) } }
    @objc func showOptions() { if options.isShown { options.performClose(nil) } else { options.show(relativeTo: optionsButton.bounds, of: optionsButton, preferredEdge: .minY) } }
    @objc func showFilesMenu() {
        guard let app else { return }
        let menu = NSMenu(); menu.autoenablesItems = false
        for (title, target, action, enabled) in [("Choose audio…", app, #selector(AppDelegate.chooseRecording), !app.isBusy), ("Show recording in Finder", app, #selector(AppDelegate.revealRecording), !app.isBusy && app.hasAudio),
                                                 ("Open original MoM", self, #selector(openSource), current?.sourceHTML.map { FileManager.default.fileExists(atPath: $0) } == true),
                                                 ("Edit dictionary…", self, #selector(openDictionary), true)] as [(String, AnyObject, Selector, Bool)] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); item.target = target; item.isEnabled = enabled
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.height), in: moreButton)
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { loading || (app?.isBusy != true && flush()) }
    func tableViewSelectionDidChange(_ notification: Notification) { if !loading { loadSelection() } }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === search { if flush() { reload() } } else { changed() }
    }
    func textDidChange(_ notification: Notification) { changed() }
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let word = selectedWord
        if !word.isEmpty, word.count <= 60 { menu.insertItem(withTitle: "Correct “\(word)”…", action: #selector(correctWord), keyEquivalent: "", at: 0).target = self; menu.insertItem(.separator(), at: 1) }
        return menu
    }
    private var selectedWord: String { (editor.string as NSString).substring(with: editor.selectedRange()).trimmingCharacters(in: .whitespacesAndNewlines) }
    @objc func correctWord() {
        let wrong = selectedWord
        Theme.prompt("Right spelling of “\(wrong)”", "Corrects this meeting's notes and minutes, and goes in the dictionary that later minutes, answers and cards use. The transcript keeps what was heard.",
                     value: wrong, button: "Correct", in: window) { [weak self] right in self?.correct(wrong, right) }
    }
    func correct(_ wrong: String, _ right: String) {
        guard right != wrong, flush(), var note = current else { return }
        do {
            try Terms.add(right, heard: wrong)
            note.body = Terms.fix(note.body, wrong, right); note.mom = note.mom.map { Terms.fix($0, wrong, right) }; note.updated = Date()
            try store.save(note); renderBody(); say("Added to the dictionary.")
        } catch { app?.showError(error) }
    }
    @objc func openDictionary() { do { try Terms.prepare(); NSWorkspace.shared.open(Terms.file) } catch { app?.showError(error) } }
    func changed() {
        guard !loading, currentID != nil else { return }
        dirty = true; pendingSave?.invalidate()
        pendingSave = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in _ = self?.flush() }
    }
    @discardableResult func flush() -> Bool {
        pendingSave?.invalidate(); pendingSave = nil
        guard dirty, var note = current else { return true }
        note.title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if note.title.isEmpty { note.title = "New meeting" }
        note.attendees = attendees.stringValue
        if activeTab == 0 { note.body = editor.string } else if activeTab == 2 && note.mom != nil { note.mom = renderedPrefix + editor.string }
        note.updated = Date()
        do {
            try store.save(note); dirty = false
            if let index = filtered.firstIndex(where: { $0.id == note.id }) { filtered[index] = note; table.reloadData(forRowIndexes: [index], columnIndexes: [0]) }
            return true
        } catch { app?.status.stringValue = "Could not save: " + error.localizedDescription; return false }
    }
    @objc func tabChanged() { if flush() { open(tab: tabs.selectedSegment) } else { tabs.selectedSegment = activeTab } }
    func open(tab: Int) {
        activeTab = tab; tabs.selectedSegment = tab
        loading = true; renderBody(); editor.undoManager?.removeAllActions(); loading = false
    }
    func startNote() throws -> String {
        let id = try store.newNote(); search.stringValue = ""; activeTab = 0; tabs.selectedSegment = 0; reload(select: id); return id
    }
    @objc func addNote() {
        guard app?.isBusy != true, flush() else { return }
        do { _ = try startNote(); showBoard(false); window?.makeFirstResponder(titleField); titleField.selectText(nil) } catch { app?.showError(error) }
    }
    func ensureRecordingNote() throws -> String {
        guard flush() else { throw RecorderError.message("Save the current note before recording.") }
        if let current, current.audio == nil { return current.id }
        return try startNote()
    }
    func attachAudio(_ audio: URL, to id: String) throws {
        _ = flush(); guard var note = store.notes.first(where: { $0.id == id }) else { return }
        note.audio = audio.path
        note.audioDuration = Media.duration(of: audio)
        note.audioStart = (try? audio.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? note.created
        note.updated = Date(); try store.save(note); reload(select: id); showBoard(false)
    }
    func attachMinutes(text: URL, html: URL, transcript: URL?, to id: String) throws {
        guard flush(), var note = store.notes.first(where: { $0.id == id }) else { throw RecorderError.message("Could not update the meeting note.") }
        note.mom = try String(contentsOf: text, encoding: .utf8); note.sourceText = text.path; note.sourceHTML = html.path; note.transcriptFile = transcript?.path
        // Once the transcript has a home beside the audio, an inline copy is a second source that
        // goes stale on the next generation. Live captions still write inline until then.
        if transcript != nil { note.transcript = nil }
        if note.audioDuration == nil, let audio = note.audio { note.audioDuration = Media.duration(of: URL(fileURLWithPath: audio)) }
        note.updated = Date(); try store.save(note)
        activeTab = 2; tabs.selectedSegment = 2; reload(select: id)
    }
    func updateLive(_ entries: [LiveEntry], for id: String) {
        guard flush(), var note = store.notes.first(where: { $0.id == id }) else { return }
        note.liveEntries = entries
        let sorted = entries.sorted { $0.seconds < $1.seconds }
        func line(_ entry: LiveEntry, text: String) -> String { let seconds = Int(entry.seconds); return String(format: "[%02d:%02d] %@\n%@", seconds / 60, seconds % 60, entry.speaker, text) }
        if note.transcriptFile == nil { note.transcript = sorted.filter { !$0.original.isEmpty }.map { line($0, text: $0.original) }.joined(separator: "\n\n") }
        note.translation = sorted.filter { !$0.translated.isEmpty }.map { line($0, text: $0.translated) }.joined(separator: "\n\n")
        do { try store.save(note) } catch { app?.status.stringValue = "Live text could not be saved: " + error.localizedDescription }
        if activeTab == 1 && currentID == id { loading = true; renderBody(); loading = false; editor.scrollToEndOfDocument(nil) }
    }
    @objc func copyNote() {
        guard flush(), let note = current else { return }
        let text = activeTab == 1 ? (store.transcriptText(note) ?? "") + ((note.translation ?? "").isEmpty ? "" : "\n\nTranslation\n" + (note.translation ?? ""))
            : activeTab == 3 ? AskChat.plainText(askTurns) : editor.string
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(note.title + "\n\n" + text, forType: .string)
        say("Copied")
    }
    /// One question, one request. Everything the model answers is checked against the transcript
    /// before it is shown, and a claim whose words are not in the window it cites is labelled
    /// unsupported rather than dropped quietly.
    @objc func askForQuestion() {
        guard flush(), let app, let note = current else { return }
        let question = askField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let transcript = store.transcriptText(note) ?? "", minutes = note.mom ?? ""
        guard !transcript.isEmpty else { say("This meeting has no transcript to ask about yet"); return }
        guard !MeetingQnA.overCap([transcript, minutes, question]) else { say("This meeting is too long for one question. Search the transcript instead."); return }
        askSegments = store.transcriptSegments(note); askAnchors = store.transcriptAnchorKind(note)
        askTranscript = transcript; askNoteID = note.id
        askTurns.append(AskTurn(question: question, pending: true)); askField.stringValue = ""
        open(tab: 3)
        app.ask(question, transcript: transcript, minutes: minutes, note: note,
                onAnswer: { [weak self] payload in self?.receivedQuestion(question, payload, note.id) },
                onRefusal: { [weak self] reason in
                    guard let self else { return }
                    if self.askTurns.last?.pending == true { self.askTurns.removeLast() }
                    // The question is not lost with the request: it goes back in the field to send again.
                    if self.askField.stringValue.isEmpty { self.askField.stringValue = question }
                    self.renderBody(); self.app?.status.stringValue = reason
                })
    }
    func receivedQuestion(_ question: String, _ payload: [String: Any], _ askedNoteID: String) {
        // An answer that lands after the operator has moved to another meeting cannot be graded here:
        // the windows and the transcript it would be checked against belong to the meeting it was
        // asked about. Silently dropping it into the open thread would grade one meeting on another's
        // evidence, so it is refused out loud instead.
        guard askedNoteID == currentID, askedNoteID == askNoteID else { say("The answer arrived after you left that meeting. Ask again there."); return }
        let answer = (payload["answer"] as? String) ?? ""
        var turn = AskTurn(question: question, answer: answer.isEmpty ? "The endpoint returned nothing." : answer)
        let quotes = MeetingQnA.quotes((payload["quotes"] as? [[String: Any]]) ?? [])
        // Three honest states: the words are in the cited window, they are in the meeting but the
        // citation is one slice off, or they are not in the meeting at all.
        turn.cites = quotes.map { quote in
            if askSegments.isEmpty { return (quote.quote, "", MeetingQnA.groundedInTranscript(quote, askTranscript) ? "no timestamps" : "unsupported") }
            if MeetingQnA.grounded(quote, in: askSegments) { return (quote.quote, MeetingQnA.citationLabel(quote, anchors: askAnchors), "traced") }
            if let found = MeetingQnA.locate(quote, in: askSegments) { return (quote.quote, MeetingQnA.windowLabel(found) + ", not " + MeetingQnA.citationLabel(quote, anchors: askAnchors), "wrong window") }
            return (quote.quote, "", "unsupported")
        }
        func count(_ statuses: String...) -> Int { turn.cites.filter { statuses.contains($0.status) }.count }
        if quotes.isEmpty { turn.tally = payload["answered"] as? Bool == false ? "" : "This answer cites nothing from the transcript" }
        else {
            turn.tally = "\(count("traced", "no timestamps")) of \(quotes.count) claims traced"
            if count("wrong window") > 0 { turn.tally += ", \(count("wrong window")) said at another time" }
            if count("unsupported") > 0 { turn.tally += ", \(count("unsupported")) not in the transcript" }
        }
        if let spend = payload["spend"] as? [String: Any], let requests = spend["requests"] as? Int {
            let provider = (payload["provider"] as? String) ?? ""
            turn.cost = "\(requests) request\(requests == 1 ? "" : "s") to \(provider == "gateway" ? Provider.gateway.label : provider), \((payload["model"] as? String) ?? "")"
        }
        if let last = askTurns.lastIndex(where: { $0.pending }) { askTurns[last] = turn } else { askTurns.append(turn) }
        open(tab: 3)
    }

    /// Draws the thread into the Ask canvas for the width the scroll view has now.
    func rebuildAsk(scrollToEnd: Bool = true) {
        askLaidOutWidth = contentScroll.contentSize.width
        let width = askLaidOutWidth - askStack.edgeInsets.left - askStack.edgeInsets.right
        askStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, turn) in askTurns.enumerated() {
            for row in [AskChat.question(turn.question, width: width),
                        turn.pending ? AskChat.pending() : AskChat.answer(turn, index: index, expanded: askExpanded.contains(index), width: width, target: self, toggle: #selector(toggleEvidence(_:)))] {
                askStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
        }
        askStack.layoutSubtreeIfNeeded()
        askCanvas.frame = NSRect(x: 0, y: 0, width: askLaidOutWidth, height: max(askStack.fittingSize.height, contentScroll.contentSize.height))
        if scrollToEnd {
            contentScroll.contentView.scroll(to: NSPoint(x: 0, y: askCanvas.frame.height - contentScroll.contentSize.height))
            contentScroll.reflectScrolledClipView(contentScroll.contentView)
        }
    }
    @objc func askSuggestion(_ sender: NSButton) { askField.stringValue = sender.title; askForQuestion() }
    @objc func toggleEvidence(_ sender: NSButton) {
        askExpanded.formSymmetricDifference([sender.tag]); rebuildAsk(scrollToEnd: false)
    }

    @objc func openSource() { if let path = current?.sourceHTML { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
    @objc func optionsChanged() {
        guard let app else { return }
        app.defaults.set(live.state == .on, forKey: "liveEnabled"); app.defaults.set(liveProvider.indexOfSelectedItem == 1 ? "gateway" : "openai", forKey: "liveProvider")
        app.defaults.set(targetLanguage.indexOfSelectedItem == 0 ? "th" : "en", forKey: "translationTarget"); arrange()
    }
    func updatePrivacy() {
        guard let app else { return }
        let gateway = Provider.gateway.label, asr = ["gateway": gateway, "openai": "OpenAI"][app.afterMeetingASR]
        let target = live.state == .on ? (liveProvider.indexOfSelectedItem == 0 ? "OpenAI" : gateway) : asr
        privacy.stringValue = target.map { live.state == .on ? "Audio goes to \($0) while you record." : "Audio stays on this Mac until you generate minutes, then goes to \($0)." } ?? "Audio stays on this Mac."
        if target == gateway, app.defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true { privacy.stringValue += " OpenAI is used if it is unavailable." }
        optionsButton.title = live.state == .on ? "Live, " + (targetLanguage.titleOfSelectedItem ?? "") : ""
        optionsButton.imagePosition = live.state == .on ? .imageLeading : .imageOnly; optionsButton.contentTintColor = live.state == .on ? Theme.accent : Theme.muted
    }

    /// Who the next request goes to. Ask has no Codex path: app.ask sends it to the gateway instead.
    var textProvider: Provider {
        guard let app else { return .gateway }
        return app.summaryProvider == .codex && !askBar.isHidden ? .gateway : app.summaryProvider
    }
    func refreshModelChoices() {
        guard let app else { return }
        let selected = textProvider, menu = NSMenu()
        func add(_ title: String, _ provider: Provider, _ model: String, to menu: NSMenu) {
            let item = menu.addItem(withTitle: title, action: #selector(chooseModel(_:)), keyEquivalent: ""); item.target = self
            item.representedObject = [provider.rawValue, model]; item.state = provider == selected && (provider == .codex || model == app.modelID(provider)) ? .on : .off
        }
        menu.addItem(withTitle: !selected.configured ? "Choose a model" : selected == .codex ? selected.label : selected.label + ", " + app.modelID(selected), action: nil, keyEquivalent: "")
        for provider in [Provider.gateway, .openai] where provider.configured {
            menu.addItem(.sectionHeader(title: provider.label))
            let chosen = app.modelID(provider), configured = Endpoints.shared.model("llm", provider)
            // Model IDs are deployment-specific, so the configured and the stored model are always offered on top of the filtered catalog.
            let nonText = ["embedding", "asr", "whisper", "transcribe", "tts", "realtime", "audio", "image", "ocr", "speech", "stt"]
            var options = (app.defaults.stringArray(forKey: "models." + provider.account) ?? (provider == .openai ? ["gpt-6.1-terra", "gpt-6-luna"] : [])).filter { !nonText.contains(where: $0.lowercased().contains) }
            for model in [configured, chosen] where !model.isEmpty && !options.contains(model) { options.insert(model, at: 0) }
            guard options.count > 12 else { options.forEach { add($0, provider, $0, to: menu) }; continue }
            add(chosen, provider, chosen, to: menu)
            let all = NSMenu(); options.forEach { add($0, provider, $0, to: all) }
            menu.addItem(withTitle: "All \(options.count) models", action: nil, keyEquivalent: "").submenu = all
        }
        if askBar.isHidden { menu.addItem(.sectionHeader(title: "Codex")); add("Signed-in Codex", .codex, "", to: menu) }
        menu.addItem(.separator()); menu.addItem(withTitle: "Refresh models", action: #selector(refreshModels), keyEquivalent: "").target = self
        modelPicker.menu = menu; modelPicker.toolTip = "Writes the minutes and answers questions: " + (modelPicker.title)
    }
    @objc func chooseModel(_ sender: NSMenuItem) {
        guard let app, let choice = sender.representedObject as? [String], let provider = Provider(rawValue: choice[0]) else { return }
        app.summaryProvider = provider; app.defaults.set(provider.rawValue, forKey: "summaryProvider")
        if provider != .codex { app.defaults.set(choice[1], forKey: "model." + provider.account) }
        arrange()
    }
    @objc func refreshModels() {
        guard let app else { return }
        say("Loading models…")
        Task { @MainActor in
            var count = 0, failure: Error?
            for provider in [Provider.gateway, .openai] where provider.configured {
                do { let models = try await APIClient.shared.models(provider); app.defaults.set(models, forKey: "models." + provider.account); count += models.count }
                catch { failure = error }
            }
            arrange()
            if let failure, count == 0 { app.showError(failure) } else { say("\(count) models available") }
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { if flush() { app?.enterBackground() }; return false }
}

enum Media {
    /// How long a recording is, read once when the meeting is attached. AVFoundation rather than
    /// ffprobe, which costs about 60 ms and may not be installed.
    static func duration(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
    /// The one place meeting length is formatted, so the row and the header can never disagree.
    static func length(_ seconds: Double?) -> String {
        guard let seconds, seconds >= 1 else { return "" }
        let whole = Int(seconds.rounded()), hours = whole / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, whole % 3600 / 60, whole % 60)
                         : String(format: "%d:%02d", whole % 3600 / 60, whole % 60)
    }
}

final class LiveCollector {
    weak var workspace: NotesController?
    let noteID: String
    var entries: [String: LiveEntry] = [:]
    var timer: Timer?
    init(workspace: NotesController, noteID: String) { self.workspace = workspace; self.noteID = noteID }
    func receive(_ entry: LiveEntry) {
        entries[entry.id] = entry
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: false) { [weak self] _ in self?.flush() } }
    }
    func flush() { timer?.invalidate(); timer = nil; workspace?.updateLive(Array(entries.values), for: noteID) }
}

/// Builds the real workspace window from a throwaway store and walks its modes, tabs and states.
/// Every unit test passed while the app could not open a window: AppKit threw from
/// NotesController.init, swallowed it, and left a process with no window and no menu-bar item. Here
/// the same exception is outside AppKit's catch, so it ends the process with a failure.
func workspaceSelfTest() throws {
    func check(_ holds: Bool, _ failure: String) throws { if !holds { throw RecorderError.message(failure) } }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-ui-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // The workspace writes to the defaults domain. The test starts from an empty one and puts the
    // person's own back afterwards.
    let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    let saved = UserDefaults.standard.persistentDomain(forName: domain)
    UserDefaults.standard.removePersistentDomain(forName: domain)
    defer {
        if let saved { UserDefaults.standard.setPersistentDomain(saved, forName: domain) } else { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }
    let store = try NotesStore(root: root.appendingPathComponent("Notes"))
    func write(_ text: String, _ name: String) throws -> String {
        let file = root.appendingPathComponent(name); try text.write(to: file, atomically: true, encoding: .utf8); return file.path
    }
    setenv("MEET_ENDPOINTS", try write(#"{"gateway":"https://llm-gateway.corp.internal/v1","models":{"asr":{"gateway":"speech-large"},"llm":{"gateway":"text-large"}}}"#, "endpoints.json"), 1)
    let audio = try write("audio", "meeting.m4a")
    let speech = ["They will test two shops first, and we send a short report every Monday.",
                  "ลูกค้าอยากได้ราคาภายในวันศุกร์ แล้วเราค่อยคุยเรื่องคลังสินค้าอีกที", "Think about how we price the kiosks."]
    _ = try write(String(decoding: JSONSerialization.data(withJSONObject: ["segments": speech.enumerated().map { ["start": $0.offset * 180, "end": $0.offset * 180 + 180, "text": $0.element] as [String: Any] }]), as: UTF8.self), "transcript.json")
    let transcript = try write(speech.enumerated().map { "[00:0\($0.offset * 3):00–00:0\($0.offset * 3 + 3):00] \($0.element)" }.joined(separator: "\n"), "transcript.txt")
    let actions = ["Nid — Send Acme the pilot plan with the two shops and the weekly report format | Target: Friday", "Somchai — ส่งใบเสนอราคา Blue Kite แบบ 4 ชุด ให้ลูกค้า | Target: 19 Dec", "TBC — Book the room for the January review | Target: TBC (to confirm)", "Model — Compare three printer vendors and what each one charges for a comparable setup, so the team can place the offer | Target: after the pilot"]
    let minutes = "Acme pilot weekly\n2026-12-16\nDraft for review\n\nSummary\n" + ["Acme will test the kiosks in two shops first.", "ทีมจะส่ง feedback รายสัปดาห์ให้ลูกค้าทุกวันศุกร์ และสรุปปัญหาที่พบเป็นข้อ ๆ", "The offer starts with four kiosks and grows to six when the shops ask for more."].map { "• " + $0 }.joined(separator: "\n")
        + "\n\nDecisions\n• Keep the pilot at four kiosks until the end of January.\n• Weekly touch point every Friday at 10:00.\n\nAction items\n" + actions.map { "• " + $0 }.joined(separator: "\n") + "\n\nTo confirm\n• Whether the price includes support.\n"
    for (index, (title, length)) in [("Vendor call", 1284.0), ("Board review 2027 plan and the budget for the second half", 5400), ("สรุปแผนงานไตรมาสหน้ากับทีมขาย", 3125), ("ประชุมทีม Blue Kite ประจำสัปดาห์", 2832), ("Acme pilot weekly", 3725)].enumerated() {
        let id = try store.newNote(); var note = store.notes.first { $0.id == id }!
        note.title = title; note.audioDuration = length; note.created = Date(timeIntervalSince1970: 1_797_300_000 + Double(index) * 90_000); note.updated = note.created; note.attendees = "Model, พี่เอ, Nid"
        if index == 4 { note.body = "Ask Acme who signs the pilot.\nราคาต้องออกก่อนศุกร์"; note.audio = audio; note.mom = minutes; note.transcriptFile = transcript
            note.sourceText = try write(minutes, "MoM.txt"); _ = try write(#"{"actions":[{"owner":"Nid","title":"Send the pilot plan","deliverable":"Send Acme the plan."},{"title":"Book the room","deliverable":"Book it."}]}"#, "MoM.json") }
        if index == 3 { note.audio = try write("audio", "second.m4a") }
        try store.save(note)
    }

    let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
    let delegate = AppDelegate()
    let workspace = NotesController(store: store, streams: try WorkstreamStore(root: root.appendingPathComponent("Workstreams")), app: delegate)
    delegate.notesController = workspace; delegate.window = workspace.window
    let window = workspace.window!
    // MEET_UI_SNAPSHOT_DIR saves each state as a PNG, so a layout can be looked at, not only built.
    let snapshots = ProcessInfo.processInfo.environment["MEET_UI_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    func snapshot(_ name: String, _ window: NSWindow) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let snapshots else { return }
        // Off-screen caching drops layer fills and the dark appearance, so the window is put on
        // screen and read back from the window server, the way a person would see it.
        if !window.isVisible { app.setActivationPolicy(.accessory); app.finishLaunching(); window.orderFrontRegardless() }
        window.display(); RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let capture = Process(); capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", snapshots.appendingPathComponent(name + ".png").path]
        try capture.run(); capture.waitUntilExit()
        try check(capture.terminationStatus == 0, "screencapture failed, Screen Recording permission is needed for snapshots")
    }
    func open(_ note: Int, tab: Int) { workspace.reload(select: store.notes[note].id); workspace.tabs.selectedSegment = tab; workspace.tabChanged() }
    let answered = store.notes[0], recorded = 1, untouched = 2

    window.setContentSize(NSSize(width: 1280, height: 820)); delegate.refresh()
    for (tab, name) in ["notes", "transcript", "mom", "ask-empty"].enumerated() {
        open(0, tab: tab); try check(workspace.activeTab == tab, "tab \(tab) did not open")
        try check(workspace.askBar.isHidden == (tab != 3) && workspace.suggestions.isHidden == (tab != 3), "tab \(tab) shows the wrong controls")
        try snapshot(name, window)
    }

    // The model is named before anything is generated, and choosing another one is stored.
    open(recorded, tab: 2); try snapshot("mom-to-generate", window)
    try check(!workspace.momBar.isHidden && workspace.modelPicker.superview === workspace.momBar && !delegate.generate.isHidden, "Generate MoM and its model are not on the empty MoM tab")
    try check(workspace.modelPicker.title == "llm-gateway, text-large", "the picker reads \(workspace.modelPicker.title)")
    delegate.defaults.set((1...30).map { "gpt-\($0)" } + ["whisper-1"], forKey: "models.OpenAI"); workspace.arrange()
    let all = workspace.modelPicker.menu!.items.compactMap(\.submenu).first
    try check(all?.items.count == 31 && all?.items.contains { $0.title == "whisper-1" } == false, "the long model list is not folded and filtered")
    workspace.chooseModel(all!.items.first { $0.title == "gpt-7" }!)
    try check(workspace.modelPicker.title == "OpenAI, gpt-7" && delegate.summaryProvider == .openai && delegate.defaults.string(forKey: "summaryProvider") == "OpenAI" && delegate.defaults.string(forKey: "model.OpenAI") == "gpt-7", "choosing a model did not store it")
    workspace.chooseModel(workspace.modelPicker.menu!.items.first { $0.title == "text-large" }!)
    open(recorded, tab: 0); try check(!workspace.momBar.isHidden, "a saved recording does not offer Generate MoM on Notes"); try snapshot("notes-to-generate", window)
    open(untouched, tab: 2); try check(workspace.momBar.isHidden && !delegate.choose.isHidden, "a meeting with no recording should ask for one"); try snapshot("mom-no-recording", window)
    delegate.phase = .recording; delegate.clock.stringValue = "00:12:47"; workspace.live.state = .on; open(untouched, tab: 0); try snapshot("recording", window)
    if snapshots != nil { workspace.showOptions(); try snapshot("recording-options", workspace.options.contentViewController!.view.window!); workspace.options.close() }
    delegate.phase = .generating; workspace.live.state = .off; delegate.progress.doubleValue = 0.4; delegate.status.stringValue = "Transcribing part 3 of 8"; open(recorded, tab: 2)
    try check(!delegate.progress.isHidden && delegate.generate.isHidden && delegate.status.superview === workspace.momBar && !workspace.modelPicker.isEnabled, "progress does not take the place of Generate MoM"); try snapshot("generating", window)
    delegate.phase = .idle; delegate.status.stringValue = ""; delegate.refresh()

    // Track: untracked, created, then listed with a checkmark.
    try check(workspace.trackMenu.title == "Track", "an untracked meeting reads \(workspace.trackMenu.title)")
    delegate.track(workspace.currentID!, in: try workspace.streams.create("Acme pilot")); open(recorded, tab: 0)
    try check(workspace.trackMenu.title == "Acme pilot" && workspace.trackMenu.menu!.items.filter { $0.state == .on }.map(\.title) == ["Acme pilot"], "the Track menu does not show the meeting's work-stream")

    // A Thai question, a long answer and quotes of three kinds, then a question still waiting.
    open(0, tab: 3); workspace.askSegments = store.transcriptSegments(answered)
    workspace.receivedQuestion("model ต้องทำอะไรบ้างครับ ลิสต์แค่ของ model หน่อย", ["answer": "Model needs to report to Acme every Monday on the two test shops.\\n· Price the kiosks for the second phase\\n· Compare three printer vendors for the labels",
        "quotes": [["quote": "test two shops first", "segment": 0, "window": [0, 180]], ["quote": "ลูกค้าอยากได้ราคาภายในวันศุกร์", "segment": 1, "window": [180, 360]], ["quote": "how we price the kiosks", "segment": 1, "window": [180, 360]], ["quote": "twelve kiosks in the north", "segment": 2, "window": [360, 540]]],
        "spend": ["requests": 1], "provider": "gateway", "model": "text-large"], answered.id)
    try check(workspace.askTurns.first?.tally == "2 of 4 claims traced, 1 said at another time, 1 not in the transcript", "the answer was graded \(workspace.askTurns.first?.tally ?? "nowhere")")
    try check(AskChat.lines(workspace.askTurns[0].answer).count == 3, "escaped newlines did not split the answer")
    try check(workspace.contentScroll.documentView === workspace.askCanvas && workspace.modelPicker.superview === workspace.askRow, "the thread or its model is not on the Ask tab")
    try snapshot("ask-answered", window)
    workspace.askTurns.append(AskTurn(question: "แล้วใครต้องส่งอะไรภายในศุกร์นี้?", pending: true)); workspace.renderBody()
    try check(workspace.askStack.arrangedSubviews.count == 4 && !workspace.askButton.isEnabled && !workspace.askField.isEnabled, "a pending question should draw its row and close the field"); try snapshot("ask-pending", window)
    func height() -> CGFloat { workspace.askStack.fittingSize.height }
    let collapsed = height(), evidence = NSButton(); evidence.tag = 0; workspace.toggleEvidence(evidence)
    try check(height() > collapsed, "showing the quotes did not grow the thread"); try snapshot("ask-expanded", window)

    // The smallest window
    window.setContentSize(NSSize(width: 960, height: 508)); try snapshot("small-ask", window)
    delegate.phase = .recording; delegate.refresh(); open(0, tab: 2); try snapshot("small-mom-recording", window)
    delegate.phase = .generating; delegate.refresh(); delegate.status.stringValue = "Transcribing part 3 of 8 with speech-large, the gateway was slow so this part is being sent again"; try snapshot("small-generating", window)
    try check(window.frame.width <= 960, "the window cannot be made as small as 960 points, it is \(window.frame.width)")
    delegate.phase = .idle; delegate.status.stringValue = ""; delegate.refresh()
    workspace.showBoard(true); try check(!workspace.board.isHidden && workspace.page.isHidden && workspace.sidebar.isHidden, "the board does not have the window to itself")
    window.setContentSize(NSSize(width: 1280, height: 820)); try boardWalk(workspace) { try snapshot($0, window) }
    window.setContentSize(NSSize(width: 960, height: 508)); workspace.board.select("c3"); try snapshot("small-board-card", window); window.setContentSize(NSSize(width: 1280, height: 820))
    workspace.board.onOpenMeeting(store.notes[recorded].id)
    try check(workspace.board.isHidden && workspace.mode.selectedSegment == 0 && workspace.currentID == store.notes[recorded].id, "opening a meeting from the board did not show it")
    workspace.search.stringValue = "no such meeting"; workspace.reload(); try check(workspace.currentID == nil && workspace.titleField.isHidden, "an empty search still shows a meeting"); try snapshot("no-matches", window)
    try snapshot("settings", SettingsController(app: delegate).window!)
    // The banner answers the first click, although it has no focus.
    var answers: [Bool?] = []
    let banner = MeetingBanner(MeetingCandidate(name: "Google Meet", title: "Meet - ประชุมทีม Blue Kite ประจำสัปดาห์")) { answers.append($0) }
    try snapshot("banner", banner); banner.contentView?.layoutSubtreeIfNeeded()
    let point = banner.record.convert(NSPoint(x: 20, y: 14), to: nil)
    func click(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: banner.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    banner.orderFrontRegardless(); app.postEvent(click(.leftMouseUp), atStart: true); banner.sendEvent(click(.leftMouseDown)); banner.close()
    try check(answers == [true], "one click on the banner's Record answered \(answers)")
    print("PASS: both modes, four tabs, minutes empty, generating and done, model picker, Track menu, Ask empty, answered, pending and expanded, recording, settings, meeting banner, smallest window")
}
