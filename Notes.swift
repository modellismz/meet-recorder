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

final class NotesController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, NSComboBoxDelegate, NSWindowDelegate {
    let store: NotesStore
    weak var app: AppDelegate?
    let search = NSSearchField()
    let table = NSTableView()
    let titleField = NSTextField()
    let attendees = NSTextField()
    let editor = NSTextView()
    let message = NSTextField(labelWithString: "Saved on this Mac")
    let meta = NSTextField(labelWithString: "")
    let tabs = QuietTabs(labels: ["Notes", "Transcript", "MoM", "Ask"], trackingMode: .selectOne, target: nil, action: nil)
    let askField = NSTextField()
    let askButton = NSButton(title: "Ask", target: nil, action: nil)
    let askBar = NSStackView()
    var askTurns: [AskTurn] = []
    var askSegments: [MeetingQnA.Segment] = []
    var askAnchors = "text"
    /// The words the question was actually answered from. A transcript with no segment file has no
    /// windows, but its claims still have to be checkable against something.
    var askTranscript = ""
    var askNoteID: String?
    /// The Ask tab draws views, not text, so it has its own canvas in the document scroll view.
    let askCanvas = FlippedBoardCanvas()
    let askStack = NSStackView()
    /// Turns whose evidence the person opened past the first few quotes.
    var askExpanded = Set<Int>()
    var askLaidOutWidth: CGFloat = 0
    let boardToggle = NSSegmentedControl(labels: ["Meetings", "Actions"], trackingMode: .selectOne, target: nil, action: nil)
    let boardCanvas = FlippedBoardCanvas()
    let boardStack = NSStackView()
    let boardFilter = NSTextField()
    var boardData: ActionBoard?
    var boardMode = false
    let askInvitation = "Ask about this meeting. Every claim in an answer is checked against the transcript, and the colour on each one says whether it held up."
    let newButton = NSButton(title: "New meeting", target: nil, action: nil)
    let live = NSButton(checkboxWithTitle: "Live translation", target: nil, action: nil)
    let liveProvider = NSPopUpButton()
    let targetLanguage = NSPopUpButton()
    let provider = NSPopUpButton()
    let model = NSComboBox()
    let privacy = NSTextField(wrappingLabelWithString: "")
    let sourceButton = NSButton(title: "Original MoM", target: nil, action: nil)
    let listScroll = NSScrollView()
    let contentScroll = NSScrollView()
    var filtered: [MeetingNote] = []
    var currentID: String?
    var pendingSave: Timer?
    var dirty = false
    var loading = false
    var activeTab = 0
    var lastSelection = -1
    var renderedPrefix = ""
    let documentCaption = NSTextField(labelWithString: "")
    let processingButton = NSButton(title: "Processing", target: nil, action: nil)
    let processingPopover = NSPopover()
    let moreButton = NSButton()
    var current: MeetingNote? { store.notes.first { $0.id == currentID } }

    init(store: NotesStore, app: AppDelegate) {
        self.store = store; self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Meet Recorder"; window.minSize = NSSize(width: 960, height: 560)
        window.appearance = NSAppearance(named: .darkAqua); window.backgroundColor = Theme.paper
        window.isReleasedWhenClosed = false; window.delegate = self; window.titlebarAppearsTransparent = true
        window.setFrameAutosaveName("MeetingWorkspace4")
        let root = SurfaceView("paper"); window.contentView = root
        let sidebarSurface = SurfaceView("sidebar"); sidebarSurface.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(sidebarSurface)
        let brand = NSTextField(labelWithString: "Meet Recorder"); brand.font = Theme.font("display", size: 14); brand.textColor = Theme.ink
        let icon = NSImageView(); icon.image = NSImage(named: NSImage.Name("NSApplicationIcon")); icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false; icon.widthAnchor.constraint(equalToConstant: 24).isActive = true; icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let brandRow = NSStackView(views: [icon, brand]); brandRow.spacing = Theme.number("space-sm")
        search.placeholderString = "Search meetings"; search.delegate = self; search.controlSize = .small; search.font = Theme.font("interface", size: 12)
        newButton.target = self; newButton.action = #selector(addNote); Theme.button(newButton)
        newButton.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil); newButton.imagePosition = .imageLeading
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("note")); table.addTableColumn(column)
        table.headerView = nil; table.rowHeight = 72; table.intercellSpacing = NSSize(width: 0, height: 4); table.dataSource = self; table.delegate = self
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle; table.backgroundColor = .clear; table.selectionHighlightStyle = .regular
        listScroll.documentView = table; listScroll.hasVerticalScroller = true; listScroll.drawsBackground = false
        boardToggle.selectedSegment = 0; boardToggle.target = self; boardToggle.action = #selector(boardModeChanged)
        boardToggle.font = Theme.font("interface", size: 11); boardToggle.setAccessibilityLabel("Show meetings or the action board")
        let sidebar = NSStackView(views: [brandRow, boardToggle, search, newButton, listScroll]); sidebar.orientation = .vertical; sidebar.alignment = .leading; sidebar.spacing = Theme.number("space-lg"); sidebar.translatesAutoresizingMaskIntoConstraints = false; sidebarSurface.addSubview(sidebar)
        titleField.font = Theme.font("display", size: Theme.number("text-title")); titleField.textColor = Theme.ink; titleField.isBezeled = false; titleField.drawsBackground = false; titleField.delegate = self; titleField.placeholderString = "Meeting title"
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        meta.font = Theme.font("interface", size: 11); meta.textColor = Theme.muted
        attendees.placeholderString = "Add attendees"; attendees.font = Theme.font("interface", size: 12); attendees.textColor = Theme.muted; attendees.isBezeled = false; attendees.drawsBackground = false; attendees.delegate = self; attendees.setAccessibilityLabel("Attendees")
        app.settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings"); app.settings.bezelStyle = .accessoryBarAction; app.settings.contentTintColor = Theme.muted
        app.settings.target = app; app.settings.action = #selector(AppDelegate.showSettings)
        let top = NSStackView(views: [titleField, app.settings]); top.spacing = Theme.number("space-lg")
        titleField.translatesAutoresizingMaskIntoConstraints = false
        app.settings.translatesAutoresizingMaskIntoConstraints = false; app.settings.widthAnchor.constraint(equalToConstant: 28).isActive = true
        let metadata = NSStackView(views: [meta, attendees]); metadata.spacing = Theme.number("space-xl")
        meta.setContentHuggingPriority(.required, for: .horizontal)
        attendees.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        app.clock.font = Theme.font("mono", size: 12); app.clock.textColor = Theme.muted
        Theme.button(app.record, primary: true); app.record.target = app; app.record.action = #selector(AppDelegate.toggleRecord)
        app.record.translatesAutoresizingMaskIntoConstraints = false; app.record.widthAnchor.constraint(equalToConstant: 106).isActive = true
        app.mic.state = .on; app.mic.font = Theme.font("interface", size: 12)
        for meter in [app.systemMeter, app.micMeter] {
            meter.levelIndicatorStyle = .continuousCapacity; meter.minValue = 0; meter.maxValue = 1; meter.warningValue = 0.85; meter.criticalValue = 0.98
            meter.translatesAutoresizingMaskIntoConstraints = false; meter.widthAnchor.constraint(equalToConstant: 72).isActive = true
        }
        live.target = self; live.action = #selector(optionsChanged); live.state = app.defaults.bool(forKey: "liveEnabled") ? .on : .off; live.font = Theme.font("interface", size: 12)
        liveProvider.addItems(withTitles: ["OpenAI Realtime", "Gateway endpoint · 8s batches"]); liveProvider.selectItem(at: app.defaults.string(forKey: "liveProvider") == "gateway" ? 1 : 0); liveProvider.target = self; liveProvider.action = #selector(optionsChanged)
        targetLanguage.addItems(withTitles: ["→ Thai", "→ English"]); targetLanguage.selectItem(at: app.defaults.string(forKey: "translationTarget") == "en" ? 1 : 0); targetLanguage.target = self; targetLanguage.action = #selector(optionsChanged)
        provider.addItems(withTitles: Provider.available.map(\.rawValue)); provider.selectItem(withTitle: app.summaryProvider.rawValue); provider.target = self; provider.action = #selector(providerChanged)
        model.isEditable = true; model.completes = true; model.usesDataSource = false; model.delegate = self; model.font = Theme.font("interface", size: 12); model.setAccessibilityLabel("MoM model")
        model.translatesAutoresizingMaskIntoConstraints = false; model.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let reloadModels = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh models")!, target: self, action: #selector(refreshModels)); reloadModels.bezelStyle = .accessoryBarAction
        func caption(_ text: String) -> NSTextField { let value = NSTextField(labelWithString: text); value.font = Theme.font("display", size: 12); value.textColor = Theme.muted; return value }
        let liveOptions = NSStackView(views: [liveProvider, targetLanguage]); liveOptions.spacing = 8
        let modelOptions = NSStackView(views: [provider, reloadModels]); modelOptions.spacing = 8
        let levels = NSStackView(views: [caption("System"), app.systemMeter, caption("Mic"), app.micMeter]); levels.spacing = 8
        privacy.font = Theme.font("interface", size: 11); privacy.textColor = Theme.muted; privacy.maximumNumberOfLines = 4
        let processing = NSStackView(views: [caption("Recording"), app.mic, levels, caption("Translation"), live, liveOptions, caption("Meeting minutes"), modelOptions, model, privacy]); processing.orientation = .vertical; processing.alignment = .leading; processing.spacing = 12; processing.edgeInsets = NSEdgeInsetsZero
        processing.translatesAutoresizingMaskIntoConstraints = false
        privacy.translatesAutoresizingMaskIntoConstraints = false; privacy.widthAnchor.constraint(equalToConstant: 344).isActive = true
        let popoverController = NSViewController(); popoverController.view = SurfaceView("panel"); popoverController.view.addSubview(processing)
        NSLayoutConstraint.activate([processing.leadingAnchor.constraint(equalTo: popoverController.view.leadingAnchor, constant: 20), processing.trailingAnchor.constraint(equalTo: popoverController.view.trailingAnchor, constant: -20), processing.topAnchor.constraint(equalTo: popoverController.view.topAnchor, constant: 20), processing.bottomAnchor.constraint(equalTo: popoverController.view.bottomAnchor, constant: -20), popoverController.view.widthAnchor.constraint(equalToConstant: 384)])
        processingPopover.contentViewController = popoverController; processingPopover.behavior = .transient; processingPopover.contentSize = NSSize(width: 384, height: max(460, processing.fittingSize.height + 40))
        processingButton.target = self; processingButton.action = #selector(showProcessing); processingButton.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil); processingButton.imagePosition = .imageLeading; processingButton.bezelStyle = .accessoryBarAction; processingButton.font = Theme.font("interface", size: 12); processingButton.contentTintColor = Theme.muted
        tabs.selectedSegment = 0; tabs.target = self; tabs.action = #selector(tabChanged)
        tabs.setWidth(72, forSegment: 0); tabs.setWidth(96, forSegment: 1); tabs.setWidth(68, forSegment: 2); tabs.setWidth(52, forSegment: 3)
        tabs.translatesAutoresizingMaskIntoConstraints = false; tabs.widthAnchor.constraint(equalToConstant: 290).isActive = true; tabs.heightAnchor.constraint(equalToConstant: 36).isActive = true
        app.copy.title = ""; app.copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy current document"); app.copy.bezelStyle = .accessoryBarAction; app.copy.contentTintColor = Theme.muted; app.copy.target = self; app.copy.action = #selector(copyNote); app.copy.toolTip = "Copy current document"
        moreButton.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Meeting files"); moreButton.bezelStyle = .accessoryBarAction; moreButton.contentTintColor = Theme.muted; moreButton.target = self; moreButton.action = #selector(showFilesMenu)
        let tabSpace = NSView(); tabSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolbar = NSStackView(views: [tabs, tabSpace, app.copy, moreButton, processingButton, app.clock, app.record]); toolbar.spacing = Theme.number("space-sm")
        for iconButton in [app.copy, moreButton] { iconButton.translatesAutoresizingMaskIntoConstraints = false; iconButton.widthAnchor.constraint(equalToConstant: 28).isActive = true }
        editor.isRichText = false; editor.font = Theme.font("body", size: Theme.number("text-body")); editor.textColor = Theme.ink; editor.textContainerInset = NSSize(width: 12, height: 20)
        editor.drawsBackground = false; editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false; editor.autoresizingMask = [.width]; editor.textContainer?.widthTracksTextView = true; editor.allowsUndo = true; editor.delegate = self
        editor.defaultParagraphStyle = DocumentFormatter.paragraph; editor.typingAttributes = DocumentFormatter.base; editor.minSize = .zero; editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        contentScroll.documentView = editor; contentScroll.hasVerticalScroller = true; contentScroll.drawsBackground = false
        Theme.button(app.generate); app.generate.target = app; app.generate.action = #selector(AppDelegate.generateOrOpen)
        Theme.button(app.cancel); app.cancel.target = app; app.cancel.action = #selector(AppDelegate.cancelGeneration); app.cancel.isHidden = true
        app.choose.target = app; app.choose.action = #selector(AppDelegate.chooseRecording); app.reveal.target = app; app.reveal.action = #selector(AppDelegate.revealRecording)
        sourceButton.target = self; sourceButton.action = #selector(openSource)
        documentCaption.font = Theme.font("interface", size: 11); documentCaption.textColor = Theme.muted
        let bodySpace = NSView(); bodySpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        boardFilter.placeholderString = "Filter actions"
        boardFilter.font = Theme.font("interface", size: 12); boardFilter.delegate = self
        boardFilter.setAccessibilityLabel("Filter the action board")
        boardFilter.translatesAutoresizingMaskIntoConstraints = false; boardFilter.widthAnchor.constraint(equalToConstant: 240).isActive = true
        boardFilter.isHidden = true
        let documentTools = NSStackView(views: [documentCaption, bodySpace, boardFilter, app.generate, app.cancel]); documentTools.spacing = 8
        askField.placeholderString = "Ask about this meeting · press Return to send"
        // The body face has Thai glyphs; the interface face does not, so a Thai question mixed two fonts.
        askField.font = Theme.font("body", size: 14); askField.controlSize = .large
        askField.setAccessibilityLabel("Question about this meeting")
        askField.target = self; askField.action = #selector(askForQuestion)
        askField.focusRingType = .default
        askField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        Theme.button(askButton, primary: true)
        askButton.target = self; askButton.action = #selector(askForQuestion)
        askButton.toolTip = "Ask this question about this meeting"
        askBar.orientation = .vertical; askBar.alignment = .leading; askBar.spacing = 6
        askBar.translatesAutoresizingMaskIntoConstraints = false
        askBar.isHidden = true
        let askRow = NSStackView(views: [askField, askButton]); askRow.spacing = 8
        askRow.translatesAutoresizingMaskIntoConstraints = false
        askField.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        // A constraint between two views is legal only once they share an ancestor: add first, then pin.
        askBar.addArrangedSubview(askRow)
        askRow.widthAnchor.constraint(equalTo: askBar.widthAnchor, constant: -32).isActive = true
        askStack.orientation = .vertical; askStack.alignment = .leading; askStack.spacing = 14
        askStack.edgeInsets = NSEdgeInsets(top: 20, left: 4, bottom: 24, right: 20)
        askStack.translatesAutoresizingMaskIntoConstraints = false
        askCanvas.addSubview(askStack)
        askCanvas.autoresizingMask = [.width]
        NSLayoutConstraint.activate([
            askStack.leadingAnchor.constraint(equalTo: askCanvas.leadingAnchor),
            askStack.trailingAnchor.constraint(equalTo: askCanvas.trailingAnchor),
            askStack.topAnchor.constraint(equalTo: askCanvas.topAnchor)
        ])
        // Every label in the thread is measured for one width, so a resize redraws the thread.
        contentScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: contentScroll.contentView, queue: .main) { [weak self] _ in
            guard let self, self.activeTab == 3, !self.boardMode,
                  abs(self.contentScroll.contentSize.width - self.askLaidOutWidth) > 1 else { return }
            self.rebuildAsk(scrollToEnd: false)
        }
        boardStack.orientation = .vertical; boardStack.alignment = .leading; boardStack.spacing = 10
        boardStack.edgeInsets = NSEdgeInsets(top: 16, left: 12, bottom: 24, right: 12)
        boardStack.translatesAutoresizingMaskIntoConstraints = false
        // The canvas keeps autoresizing so the outer scroll view can grow it, and rebuildBoard sets
        // its height from the rows. Pinning all four edges of the stack to it instead fights the
        // scroll view for the canvas's height, and a long board ends with no way to reach the bottom.
        boardCanvas.addSubview(boardStack)
        boardCanvas.autoresizingMask = [.width]
        NSLayoutConstraint.activate([
            boardStack.leadingAnchor.constraint(equalTo: boardCanvas.leadingAnchor),
            boardStack.trailingAnchor.constraint(equalTo: boardCanvas.trailingAnchor),
            boardStack.topAnchor.constraint(equalTo: boardCanvas.topAnchor, constant: 4)
        ])
        app.progress.isIndeterminate = false; app.progress.minValue = 0; app.progress.maxValue = 1; app.progress.style = .bar; app.progress.isHidden = true
        app.status.font = Theme.font("interface", size: 11); app.status.textColor = Theme.muted; app.status.maximumNumberOfLines = 2
        message.font = Theme.font("interface", size: 10); message.textColor = Theme.muted
        let footerSpace = NSView(); footerSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [app.status, footerSpace, message]); footer.spacing = 12
        let separator = NSBox(); separator.boxType = .separator; separator.borderColor = Theme.color("rule")
        let detail = NSStackView(views: [top, metadata, toolbar, separator, documentTools, contentScroll, askBar, app.progress, footer]); detail.orientation = .vertical; detail.alignment = .leading; detail.spacing = Theme.number("space-md"); detail.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(detail)
        for view in [listScroll, contentScroll] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            sidebarSurface.leadingAnchor.constraint(equalTo: root.leadingAnchor), sidebarSurface.topAnchor.constraint(equalTo: root.topAnchor), sidebarSurface.bottomAnchor.constraint(equalTo: root.bottomAnchor), sidebarSurface.widthAnchor.constraint(equalToConstant: 240),
            sidebar.leadingAnchor.constraint(equalTo: sidebarSurface.leadingAnchor, constant: 16), sidebar.trailingAnchor.constraint(equalTo: sidebarSurface.trailingAnchor, constant: -16), sidebar.topAnchor.constraint(equalTo: sidebarSurface.topAnchor, constant: 24), sidebar.bottomAnchor.constraint(equalTo: sidebarSurface.bottomAnchor, constant: -20),
            detail.leadingAnchor.constraint(equalTo: sidebarSurface.trailingAnchor, constant: 32), detail.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -32), detail.topAnchor.constraint(equalTo: root.topAnchor, constant: 24), detail.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            search.widthAnchor.constraint(equalTo: sidebar.widthAnchor), listScroll.widthAnchor.constraint(equalTo: sidebar.widthAnchor)
        ])
        for view in [top, metadata, toolbar, separator, documentTools, contentScroll, askBar, app.progress, footer] { view.translatesAutoresizingMaskIntoConstraints = false; view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true }
        window.center(); refreshModelChoices(); reload(select: app.defaults.string(forKey: "lastNoteID")); updatePrivacy()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MeetingRow() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let note = filtered[row]
        let title = NSTextField(labelWithString: note.title); title.font = Theme.font("display", size: 12); title.textColor = Theme.ink; title.lineBreakMode = .byTruncatingTail
        let date = NSTextField(labelWithString: Theme.date(note) + Media.lengthSuffix(note.audioDuration)); date.font = Theme.font("interface", size: 10); date.textColor = Theme.muted
        let preview = NSTextField(labelWithString: note.body.isEmpty ? (note.mom == nil ? "Meeting notes" : "Minutes ready") : note.body.replacingOccurrences(of: "\n", with: " "))
        preview.font = Theme.font("interface", size: 10); preview.textColor = Theme.muted; preview.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [title, date, preview]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4; stack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 8)
        for label in [title, date, preview] { label.translatesAutoresizingMaskIntoConstraints = false; label.widthAnchor.constraint(lessThanOrEqualToConstant: 178).isActive = true }
        return stack
    }
    func reload(select id: String? = nil) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        let unique = store.notes.sorted { $0.created > $1.created }.filter { seen.insert($0.audio ?? $0.id).inserted }
        filtered = unique.sorted { $0.updated > $1.updated }.filter { query.isEmpty || ($0.title + "\n" + $0.body + "\n" + ($0.mom ?? "") + "\n" + (store.transcriptText($0) ?? "")).localizedCaseInsensitiveContains(query) }
        loading = true; table.reloadData()
        boardData = ActionBoardLoader.load(store.notes)
        if boardMode { rebuildBoard() }
        let index = filtered.firstIndex(where: { $0.id == (id ?? currentID) }) ?? (filtered.isEmpty ? nil : 0)
        if let index { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) } else { table.deselectAll(nil) }
        loading = false; loadSelection()
    }
    func loadSelection() {
        loading = true
        let note = filtered.indices.contains(table.selectedRow) ? filtered[table.selectedRow] : nil
        currentID = note?.id; app?.defaults.set(currentID, forKey: "lastNoteID")
        titleField.stringValue = note?.title ?? ""; attendees.stringValue = note?.attendees ?? app?.defaults.string(forKey: "nameAliases") ?? ""
        titleField.isEnabled = note != nil; attendees.isEnabled = note != nil
        meta.stringValue = note.map { Theme.date($0) + Media.lengthSuffix($0.audioDuration) } ?? "Your meeting workspace"
        if let audio = note?.audio { app?.select(URL(fileURLWithPath: audio)) } else { app?.selected = nil; app?.minutes = nil; app?.minutesText = nil; app?.refresh() }
        if currentID != askNoteID { askTurns = []; askExpanded = []; askNoteID = currentID; askSegments = []; askAnchors = note.map(store.transcriptAnchorKind) ?? "text" }
        renderBody(); editor.undoManager?.removeAllActions(); dirty = false
        sourceButton.isEnabled = note?.sourceHTML.map { FileManager.default.fileExists(atPath: $0) } ?? false
        message.stringValue = note == nil ? (search.stringValue.isEmpty ? "Create a meeting to start taking notes" : "No matching meetings") : "Saved locally"
        loading = false
    }
    func renderBody() {
        let note = current
        let formatted: FormattedDocument
        if activeTab == 0 { formatted = DocumentFormatter.plain(note?.body ?? "") }
        else if activeTab == 1 { formatted = DocumentFormatter.transcript(note.flatMap(store.transcriptText) ?? "", translation: note?.translation ?? "") }
        else if activeTab == 2 { formatted = DocumentFormatter.minutes(note?.mom ?? "Generate meeting minutes when your recording is ready.", title: note?.title ?? "") }
        else { formatted = DocumentFormatter.plain(AskChat.plainText(askTurns)) }
        renderedPrefix = formatted.prefix
        editor.textStorage?.setAttributedString(formatted.text); editor.typingAttributes = DocumentFormatter.base
        editor.isEditable = note != nil && (activeTab == 0 || (activeTab == 2 && note?.mom != nil))
        editor.setAccessibilityLabel(["Meeting notes", "Meeting transcript", "Meeting minutes", "Answers about this meeting"][activeTab])
        documentCaption.stringValue = ["Your notes", "Transcript", "Draft · review before sharing", "Answers · citations checked"][activeTab]
        askBar.isHidden = activeTab != 3 || boardMode
        let waiting = askTurns.contains { $0.pending }
        askButton.isEnabled = note != nil && !waiting; askField.isEnabled = note != nil && !waiting
        if !boardMode {
            let chat = activeTab == 3
            if contentScroll.documentView !== (chat ? askCanvas : editor) { contentScroll.documentView = chat ? askCanvas : editor }
            editor.isHidden = chat
            if chat { rebuildAsk() }
        }
        if activeTab == 3 && note != nil { window?.makeFirstResponder(askField) }
        app?.generate.isHidden = activeTab != 2 && note?.mom != nil
    }
    /// The board reads every meeting's structured minutes, so it is cross-meeting and does not
    /// belong to the selected row. Swapping the document view keeps one layout instead of a second
    /// window that could disagree with the first about what is on the board.
    @objc func boardModeChanged() {
        boardMode = boardToggle.selectedSegment == 1
        contentScroll.documentView = boardMode ? boardCanvas : editor
        boardFilter.isHidden = !boardMode
        editor.isHidden = boardMode
        if boardMode { askBar.isHidden = true }
        documentCaption.stringValue = boardMode ? "Actions · read from each meeting's structured minutes" : "Your notes"
        if boardMode { rebuildBoard() } else { renderBody() }
    }

    func rebuildBoard() {
        let query = boardFilter.stringValue
        let board = ActionBoardLoader.filter(boardData ?? ActionBoardLoader.load(store.notes), query)
        boardStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if board.total == 0 {
            let empty = NSTextField(labelWithString: query.isEmpty
                ? "No structured actions yet. Generate meeting minutes to get them."
                : "No actions match “\(query)”")
            empty.font = Theme.font("interface", size: 12); empty.textColor = Theme.muted
            boardStack.addArrangedSubview(empty)
        }
        for group in board.groups {
            let heading = NSTextField(labelWithString: group.owner == ActionBoardLoader.unassigned
                ? group.owner.uppercased() : group.owner)
            heading.font = Theme.font("display", size: Theme.number("text-body"))
            heading.textColor = group.owner == ActionBoardLoader.unassigned ? Theme.muted : Theme.ink
            boardStack.addArrangedSubview(heading)
            for item in group.items {
                let chip = NSTextField(labelWithString: item.status.isEmpty ? "agreed" : item.status)
                chip.font = Theme.font("interface", size: 10)
                chip.textColor = Theme.color(item.status == "confirm" ? "danger" : "accent-ink")
                let deliverable = NSTextField(labelWithString: item.deliverable)
                deliverable.font = Theme.font("interface", size: Theme.number("text-body"))
                deliverable.lineBreakMode = .byWordWrapping; deliverable.maximumNumberOfLines = 3
                deliverable.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let meeting = NSButton(title: item.meeting, target: self, action: #selector(openBoardMeeting(_:)))
                meeting.bezelStyle = .inline; meeting.contentTintColor = Theme.muted
                meeting.font = Theme.font("interface", size: 10); meeting.toolTip = item.deliverable
                meeting.identifier = NSUserInterfaceItemIdentifier(item.noteID)
                let pieces = NSStackView(views: [chip, deliverable, meeting])
                pieces.orientation = .vertical; pieces.alignment = .leading; pieces.spacing = 3
                if item.possiblyStale {
                    let stale = NSTextField(labelWithString: "possibly stale · the minutes were written before the last edit in the app")
                    stale.font = Theme.font("interface", size: 10); stale.textColor = Theme.muted
                    pieces.addArrangedSubview(stale)
                }
                if !item.target.isEmpty {
                    let target = NSTextField(labelWithString: "target · " + item.target)
                    target.font = Theme.font("interface", size: 10); target.textColor = Theme.muted
                    pieces.addArrangedSubview(target)
                }
                boardStack.addArrangedSubview(pieces)
                pieces.widthAnchor.constraint(equalTo: boardStack.widthAnchor, constant: -32).isActive = true
            }
        }
        if !board.skipped.isEmpty {
            let note = NSTextField(labelWithString: "\(board.skipped.count) meeting\(board.skipped.count == 1 ? "" : "s") skipped · the minutes file could not be read (\(board.skipped.prefix(3).joined(separator: ", ")))")
            note.font = Theme.font("interface", size: 10); note.textColor = Theme.muted; note.maximumNumberOfLines = 2
            boardStack.addArrangedSubview(note)
        }
        boardStack.layoutSubtreeIfNeeded()
        boardCanvas.frame = NSRect(x: 0, y: 0, width: max(contentScroll.contentSize.width, 360),
                                   height: boardStack.fittingSize.height + 36)
        message.stringValue = "\(board.total) actions · \(board.groups.count) owner\(board.groups.count == 1 ? "" : "s")"
            + (board.skipped.isEmpty ? "" : " · \(board.skipped.count) skipped")
    }

    @objc func openBoardMeeting(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        boardMode = false; boardToggle.selectedSegment = 0
        contentScroll.documentView = editor; boardFilter.isHidden = true
        editor.isHidden = false; renderBody()
        reload(select: id)
    }

    @objc func showProcessing() {
        if processingPopover.isShown { processingPopover.performClose(nil) }
        else { processingPopover.show(relativeTo: processingButton.bounds, of: processingButton, preferredEdge: .minY) }
    }
    @objc func showFilesMenu() {
        guard let app else { return }
        let menu = NSMenu()
        let choose = menu.addItem(withTitle: "Choose audio…", action: #selector(AppDelegate.chooseRecording), keyEquivalent: ""); choose.target = app; choose.isEnabled = !app.isBusy
        let reveal = menu.addItem(withTitle: "Show recording in Finder", action: #selector(AppDelegate.revealRecording), keyEquivalent: ""); reveal.target = app; reveal.isEnabled = app.reveal.isEnabled
        let original = menu.addItem(withTitle: "Open original MoM", action: #selector(openSource), keyEquivalent: ""); original.target = self; original.isEnabled = sourceButton.isEnabled
        menu.autoenablesItems = false
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.height), in: moreButton)
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { loading || (app?.isBusy != true && flush()) }
    func tableViewSelectionDidChange(_ notification: Notification) { if !loading { loadSelection() } }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === search { if flush() { reload() } }
        else if notification.object as? NSTextField === boardFilter { rebuildBoard() }
        else if notification.object as? NSComboBox === model { app?.defaults.set(model.stringValue, forKey: "model." + (app?.summaryProvider.account ?? "OpenAI")) }
        else { changed() }
    }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let app else { return }; app.defaults.set(model.stringValue, forKey: "model." + app.summaryProvider.account)
    }
    func textDidChange(_ notification: Notification) { changed() }
    func changed() {
        guard !loading, currentID != nil else { return }
        dirty = true; message.stringValue = "Saving…"; pendingSave?.invalidate()
        pendingSave = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in _ = self?.flush() }
    }
    @discardableResult func flush() -> Bool {
        pendingSave?.invalidate(); pendingSave = nil
        guard dirty, var note = current else { return true }
        note.title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if note.title.isEmpty { note.title = "New meeting" }
        note.attendees = attendees.stringValue
        if activeTab == 0 { note.body = editor.string } else if activeTab == 2 { note.mom = renderedPrefix + editor.string }
        note.updated = Date()
        do {
            try store.save(note); dirty = false; message.stringValue = "Saved"
            if let index = filtered.firstIndex(where: { $0.id == note.id }) {
                filtered[index] = note
                if let row = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSStackView, let title = row.arrangedSubviews.first as? NSTextField { title.stringValue = note.title }
            }
            return true
        } catch { message.stringValue = "Could not save · " + error.localizedDescription; return false }
    }
    @objc func tabChanged() {
        if flush() { activeTab = tabs.selectedSegment; loading = true; renderBody(); editor.undoManager?.removeAllActions(); loading = false }
        else { tabs.selectedSegment = activeTab }
    }
    @objc func addNote() {
        guard app?.isBusy != true, flush() else { return }
        do { let id = try store.newNote(); search.stringValue = ""; activeTab = 0; tabs.selectedSegment = 0; reload(select: id); window?.makeFirstResponder(titleField); titleField.selectText(nil) }
        catch { app?.showError(error) }
    }
    func ensureRecordingNote() throws -> String {
        guard flush() else { throw RecorderError.message("Save the current note before recording.") }
        if current == nil || current?.audio != nil { let id = try store.newNote(); search.stringValue = ""; activeTab = 0; tabs.selectedSegment = 0; reload(select: id) }
        guard let currentID else { throw RecorderError.message("Could not create a meeting note.") }; return currentID
    }
    func attachAudio(_ audio: URL, to id: String) throws {
        _ = flush(); guard var note = store.notes.first(where: { $0.id == id }) else { return }
        note.audio = audio.path
        note.audioDuration = Media.duration(of: audio)
        note.audioStart = (try? audio.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? note.created
        note.updated = Date(); try store.save(note); reload(select: id)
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
        do { try store.save(note) } catch { message.stringValue = "Live text could not be saved: " + error.localizedDescription }
        if activeTab == 1 && currentID == id { loading = true; renderBody(); loading = false; editor.scrollToEndOfDocument(nil) }
    }
    @objc func copyNote() {
        guard flush(), let note = current else { return }
        let text = activeTab == 1 ? (store.transcriptText(note) ?? "") + ((note.translation ?? "").isEmpty ? "" : "\n\nTranslation\n" + (note.translation ?? "")) : editor.string
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(note.title + "\n\n" + text, forType: .string)
        message.stringValue = "Copied"
    }
    /// One question, one request. Everything the model answers is checked against the transcript
    /// before it is shown, and a claim whose words are not in the window it cites is labelled
    /// unsupported rather than dropped quietly.
    @objc func askForQuestion() {
        guard flush(), let app, let note = current else { return }
        let question = askField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { message.stringValue = "Type a question first"; return }
        let transcript = store.transcriptText(note) ?? ""
        guard !transcript.isEmpty else { message.stringValue = "This meeting has no transcript to ask about yet"; return }
        let minutes = note.mom ?? ""
        guard !MeetingQnA.overCap([transcript, minutes, question]) else {
            message.stringValue = "This meeting is too long for one question · search the transcript instead"
            return
        }
        askSegments = store.transcriptSegments(note)
        askAnchors = store.transcriptAnchorKind(note)
        askTranscript = transcript
        askNoteID = note.id
        askTurns.append(AskTurn(question: question, pending: true))
        askField.stringValue = ""
        activeTab = 3; loading = true; renderBody(); loading = false
        message.stringValue = "Asking…"
        let asked = note.id
        app.ask(question, transcript: transcript, minutes: minutes, note: note,
                onAnswer: { [weak self] payload in self?.receivedQuestion(question, payload, asked) },
                onRefusal: { [weak self] reason in
                    if let last = self?.askTurns.indices.last, self?.askTurns[last].pending == true {
                        self?.askTurns.remove(at: last)
                    }
                    // The question is not lost with the request: it goes back in the field to send again.
                    if self?.askField.stringValue.isEmpty == true { self?.askField.stringValue = question }
                    self?.renderBody()
                    self?.message.stringValue = reason
                })
    }
    func receivedQuestion(_ question: String, _ payload: [String: Any], _ askedNoteID: String) {
        // An answer that lands after the operator has moved to another meeting cannot be graded here:
        // the windows and the transcript it would be checked against belong to the meeting it was
        // asked about. Silently dropping it into the open thread would grade one meeting on another's
        // evidence, so it is refused out loud instead.
        guard askedNoteID == currentID, askedNoteID == askNoteID else {
            message.stringValue = "The answer arrived after you left that meeting · ask again here"
            return
        }
        let answer = (payload["answer"] as? String) ?? ""
        var turn = AskTurn(question: question, answer: answer.isEmpty ? "The endpoint returned nothing." : answer)
        turn.pending = false
        let quotes = MeetingQnA.quotes((payload["quotes"] as? [[String: Any]]) ?? [])
        var traced = 0, corrected = 0, unsupported = 0
        for quote in quotes {
            // Three honest states: the words are in the cited window, they are in the meeting but
            // the citation is one slice off, or they are not in the meeting at all.
            if askSegments.isEmpty {
                let inTranscript = MeetingQnA.groundedInTranscript(quote, askTranscript)
                if inTranscript { traced += 1 } else { unsupported += 1 }
                turn.cites.append((quote.quote, inTranscript ? "this transcript has no timestamps" : "",
                                   inTranscript ? "no timestamps" : "unsupported"))
            } else if MeetingQnA.grounded(quote, in: askSegments) {
                traced += 1
                turn.cites.append((quote.quote, MeetingQnA.citationLabel(quote, anchors: askAnchors), "traced"))
            } else if let found = MeetingQnA.locate(quote, in: askSegments) {
                corrected += 1
                turn.cites.append((quote.quote, "found at \(MeetingQnA.windowLabel(found)), answer cited "
                                   + MeetingQnA.citationLabel(quote, anchors: askAnchors), "wrong window"))
            } else {
                unsupported += 1
                turn.cites.append((quote.quote, "", "unsupported"))
            }
        }
        if quotes.isEmpty && payload["answered"] as? Bool != false {
            unsupported += 1
            turn.cites.append(("the answer cites nothing from the transcript", "", "unsupported"))
        }
        var tally = "\(traced) of \(quotes.count) claims traced to their window"
        if corrected > 0 { tally += " · \(corrected) cited to the wrong slice" }
        if unsupported > 0 { tally += " · \(unsupported) unsupported" }
        turn.tally = tally
        if let spend = payload["spend"] as? [String: Any], let requests = spend["requests"] as? Int {
            turn.cost = "\(requests) request\(requests == 1 ? "" : "s") · \((payload["provider"] as? String) ?? "") · \((payload["model"] as? String) ?? "")"
        }
        if let last = askTurns.lastIndex(where: { $0.pending }) { askTurns[last] = turn } else { askTurns.append(turn) }
        var summary = "\(traced) of \(quotes.count) claims traced to their window"
        if corrected > 0 { summary += " · \(corrected) cited to the wrong slice" }
        if unsupported > 0 { summary += " · \(unsupported) unsupported" }
        message.stringValue = "Answered · " + summary
        activeTab = 3; loading = true; renderBody(); loading = false
    }

    /// Draws the thread into the Ask canvas for the width the scroll view has now.
    func rebuildAsk(scrollToEnd: Bool = true) {
        let width = max(contentScroll.contentSize.width, 420)
        askLaidOutWidth = contentScroll.contentSize.width
        let rowWidth = width - askStack.edgeInsets.left - askStack.edgeInsets.right
        askStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [NSView] = []
        if askTurns.isEmpty {
            rows.append(AskChat.empty(current == nil ? "Choose a meeting to ask about it." : askInvitation,
                                      available: current != nil, width: rowWidth, target: self, ask: #selector(askSuggestion(_:))))
        }
        for (index, turn) in askTurns.enumerated() {
            rows.append(AskChat.question(turn.question, width: rowWidth))
            rows.append(turn.pending ? AskChat.pending(width: rowWidth)
                        : AskChat.answer(turn, index: index, expanded: askExpanded.contains(index), width: rowWidth,
                                         target: self, toggle: #selector(toggleEvidence(_:))))
        }
        for row in rows {
            // Added before it is pinned: a constraint between views with no common ancestor throws.
            askStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        }
        if let first = rows.first, askTurns.isEmpty { askStack.setCustomSpacing(0, after: first) }
        askStack.layoutSubtreeIfNeeded()
        let height = max(askStack.fittingSize.height, contentScroll.contentSize.height)
        askCanvas.frame = NSRect(x: 0, y: 0, width: width, height: height)
        if scrollToEnd {
            contentScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, height - contentScroll.contentSize.height)))
            contentScroll.reflectScrolledClipView(contentScroll.contentView)
        }
    }
    @objc func askSuggestion(_ sender: NSButton) {
        askField.stringValue = sender.title
        askForQuestion()
    }
    @objc func toggleEvidence(_ sender: NSButton) {
        if askExpanded.contains(sender.tag) { askExpanded.remove(sender.tag) } else { askExpanded.insert(sender.tag) }
        rebuildAsk(scrollToEnd: false)
    }

    @objc func openSource() { if let path = current?.sourceHTML { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
    @objc func optionsChanged() {
        guard let app else { return }
        app.defaults.set(live.state == .on, forKey: "liveEnabled"); app.defaults.set(liveProvider.indexOfSelectedItem == 1 ? "gateway" : "openai", forKey: "liveProvider")
        app.defaults.set(targetLanguage.indexOfSelectedItem == 0 ? "th" : "en", forKey: "translationTarget"); updatePrivacy()
    }
    func updatePrivacy() {
        guard let app else { return }
        let asr = app.afterMeetingASR
        if live.state == .on { privacy.stringValue = liveProvider.indexOfSelectedItem == 0 ? "Live audio → OpenAI · translation appears in Transcript" : "Live audio → the gateway endpoint · captions arrive in ~8-second batches" }
        else { privacy.stringValue = asr == "local" ? "Live translation off · audio stays on this Mac; transcription runs after recording" : "Live translation off · selected ASR receives audio only when you generate MoM" }
        let fallsBack = (app.defaults.object(forKey: "fallbackOpenAI") as? Bool ?? true) && asr != "local" && app.summaryProvider != .openai
        privacy.stringValue += " · MoM text → " + app.summaryProvider.rawValue + (fallsBack ? " · OpenAI fallback is on" : "")
        processingButton.title = live.state == .on ? (targetLanguage.indexOfSelectedItem == 0 ? "Live · Thai" : "Live · English") : "Processing"
        liveProvider.isEnabled = live.state == .on && !app.isBusy; targetLanguage.isEnabled = liveProvider.isEnabled
    }
    @objc func providerChanged() {
        guard let app else { return }
        app.summaryProvider = Provider(rawValue: provider.titleOfSelectedItem ?? "Codex") ?? .codex
        app.defaults.set(app.summaryProvider.rawValue, forKey: "summaryProvider"); refreshModelChoices(); updatePrivacy()
    }
    func refreshModelChoices() {
        guard let app else { return }
        let selected = app.summaryProvider
        let configured = [Endpoints.shared.model("llm", selected)].filter { !$0.isEmpty }
        let choices = app.defaults.stringArray(forKey: "models." + selected.account) ?? (selected == .gateway ? configured : configured + ["gpt-4.1-mini", "gpt-4o-mini"])
        // Model IDs are deployment-specific, so the configured model is always offered on top of the filtered catalog.
        let nonText = ["embedding", "asr", "whisper", "transcribe", "tts", "realtime", "audio", "image", "ocr", "speech", "stt"]
        var options = choices.filter { !nonText.contains(where: $0.lowercased().contains) }
        if let configuredModel = configured.first, !options.contains(configuredModel) { options.insert(configuredModel, at: 0) }
        model.removeAllItems(); model.addItems(withObjectValues: options)
        model.stringValue = app.defaults.string(forKey: "model." + selected.account) ?? (selected == .openai ? "gpt-4.1-mini" : Endpoints.shared.model("llm", selected))
        model.isEnabled = selected != .codex && !app.isBusy; model.isHidden = selected == .codex
    }
    @objc func refreshModels() {
        guard let app, app.summaryProvider != .codex else { return }
        let selected = app.summaryProvider; app.status.stringValue = "Loading models from \(selected.rawValue)…"
        Task { @MainActor in
            do { let models = try await APIClient.shared.models(selected); app.defaults.set(models, forKey: "models." + selected.account); refreshModelChoices(); app.status.stringValue = "\(models.count) models available from \(selected.rawValue)" }
            catch { app.showError(error) }
        }
    }
    func setBusy(_ busy: Bool) {
        askField.isEnabled = !busy; askButton.isEnabled = !busy
        newButton.isEnabled = !busy; search.isEnabled = !busy; provider.isEnabled = !busy; model.isEnabled = !busy && app?.summaryProvider != .codex
        live.isEnabled = !busy; updatePrivacy()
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
    static func lengthSuffix(_ seconds: Double?) -> String { length(seconds).isEmpty ? "" : " · " + length(seconds) }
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

/// Builds the real workspace window from a throwaway store, walks every tab and both sidebar modes,
/// and lays the window out. Every unit test passed while the app could not open a window: AppKit
/// threw from NotesController.init, swallowed it, and left a process with no window and no menu-bar
/// item. Here the same exception is outside AppKit's catch, so it ends the process with a failure.
func workspaceSelfTest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-ui-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // The workspace writes the selected note and the window frame to the defaults domain. Put the
    // domain back afterwards so the test never moves a person's own selection or window.
    let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    let saved = UserDefaults.standard.persistentDomain(forName: domain)
    defer {
        if let saved { UserDefaults.standard.setPersistentDomain(saved, forName: domain) } else { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }
    let store = try NotesStore(root: root.appendingPathComponent("Notes"))
    let id = try store.newNote()
    var note = store.notes.first(where: { $0.id == id })!
    note.title = "Pilot"; note.body = "Notes typed during the meeting"; note.mom = "Minutes"
    let minutes = root.appendingPathComponent("Minutes"); try FileManager.default.createDirectory(at: minutes, withIntermediateDirectories: true)
    try "minutes".write(to: minutes.appendingPathComponent("MoM.txt"), atomically: true, encoding: .utf8)
    // A board with rows draws a stack per action; an empty board draws none, so rows are needed to reach that code.
    try #"{"actions":[{"owner":"Nid","deliverable":"Send the pilot plan","target":"Friday","status":"agreed","evidence":"x"},{"owner":null,"deliverable":"Book the room","target":null,"status":"confirm","evidence":"y"}]}"#
        .write(to: minutes.appendingPathComponent("MoM.json"), atomically: true, encoding: .utf8)
    note.sourceText = minutes.appendingPathComponent("MoM.txt").path
    try store.save(note)

    let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
    let delegate = AppDelegate()
    let workspace = NotesController(store: store, app: delegate)
    guard let window = workspace.window else { throw RecorderError.message("the workspace has no window") }
    // MEET_UI_SNAPSHOT_DIR saves each state as a PNG, so a layout can be looked at, not only built.
    let snapshots = ProcessInfo.processInfo.environment["MEET_UI_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    func snapshot(_ name: String) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let snapshots else { return }
        // Off-screen caching drops layer fills and the dark appearance, so the window is put on
        // screen and read back from the window server, the way a person would see it.
        if !window.isVisible { app.setActivationPolicy(.accessory); app.finishLaunching(); window.orderFrontRegardless() }
        window.display(); RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let capture = Process(); capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", snapshots.appendingPathComponent(name + ".png").path]
        try capture.run(); capture.waitUntilExit()
        guard capture.terminationStatus == 0 else { throw RecorderError.message("screencapture failed · Screen Recording permission is needed for snapshots") }
    }
    window.setContentSize(NSSize(width: 1280, height: 820))
    for tab in 0..<4 {
        workspace.tabs.selectedSegment = tab; workspace.tabChanged()
        guard workspace.activeTab == tab else { throw RecorderError.message("tab \(tab) did not open") }
        let chat = workspace.contentScroll.documentView === workspace.askCanvas
        guard chat == (tab == 3) else { throw RecorderError.message("tab \(tab) shows the \(chat ? "chat canvas" : "editor")") }
        try snapshot("tab-\(tab)")
    }
    guard workspace.askStack.arrangedSubviews.count == 1 else { throw RecorderError.message("an empty thread should show only its invitation") }
    // A thread like the one that came out as one right-aligned wall: a Thai question, a long answer,
    // seven quotes of three kinds, then a question still waiting.
    var answered = AskTurn(question: "model ต้องทำอะไรบ้างครับ ลิสต์แค่ของ model หน่อย")
    answered.answer = "Model needs to continue engagement with CPF and other stakeholders and give weekly feedback on the four running AI use cases.\\n· Explore commercialising the Mini Token Factory on the current four-to-six GPU setup\\n· List and research the outside AI enterprise landscape in Thailand"
    answered.cites = [("the bills and CPF so now we as many be you so they already got our access to our", "window 16:53–17:03 · about 0:10 of speech", "traced"),
                      ("So they will have like around four use cases running it.", "window 17:05–17:10", "traced"),
                      ("And we will set up like the weekly,", "window 17:10–17:12", "traced"),
                      ("touch point weekly reports that feedback,", "found at 17:12–17:16, answer cited 15:00–18:00", "wrong window"),
                      ("think about that how we do the commercial with our 4GPU", "window 28:11–28:14", "traced"),
                      ("so now we have to like six gpu in the proof", "", "unsupported"),
                      ("I will put all the lists and I already do some like the outside or the market research for this topic too.", "window 15:47–15:57", "traced")]
    answered.tally = "6 of 7 claims traced to their window · 1 unsupported"; answered.cost = "1 request · gateway · qwen3.8-flash-next"
    workspace.askTurns = [answered, AskTurn(question: "แล้วใครต้องส่งอะไรภายในศุกร์นี้?", pending: true)]
    workspace.renderBody()
    guard workspace.askStack.arrangedSubviews.count == 4 else { throw RecorderError.message("two turns should draw four rows, drew \(workspace.askStack.arrangedSubviews.count)") }
    guard !workspace.askButton.isEnabled, !workspace.askField.isEnabled else { throw RecorderError.message("the field stays open while an answer is pending") }
    guard AskChat.lines(answered.answer).count == 3 else { throw RecorderError.message("escaped newlines did not split the answer") }
    try snapshot("ask-thread")
    let collapsed = workspace.askCanvas.frame.height
    let more = NSButton(); more.tag = 0; workspace.toggleEvidence(more)
    guard workspace.askCanvas.frame.height > collapsed else { throw RecorderError.message("showing all quotes did not grow the thread") }
    try snapshot("ask-thread-expanded")
    window.setContentSize(NSSize(width: 980, height: 600))
    workspace.rebuildAsk(scrollToEnd: false)
    try snapshot("ask-thread-narrow")
    workspace.boardToggle.selectedSegment = 1; workspace.boardModeChanged()
    guard workspace.boardData?.total == 2 else { throw RecorderError.message("the board fixture did not load two actions") }
    window.contentView?.layoutSubtreeIfNeeded()
    workspace.boardFilter.stringValue = "no such action"; workspace.rebuildBoard()
    window.contentView?.layoutSubtreeIfNeeded()
    workspace.boardToggle.selectedSegment = 0; workspace.boardModeChanged()
    window.contentView?.layoutSubtreeIfNeeded()
    print("PASS: workspace window built, four tabs, Ask thread empty, answered, pending and expanded, action board with rows and empty, laid out")
}
