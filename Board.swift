import AVFoundation
import Cocoa

/// One structured action from a meeting's MoM.json, with the meeting it came from.
struct ActionItem: Equatable {
    let noteID: String
    let meeting: String
    let owner: String
    let title: String
    let deliverable: String
    let target: String
    let status: String
    /// The note was edited in the app after the minutes file was written, so the minutes — and
    /// therefore this action — may no longer describe the meeting the operator last read.
    let possiblyStale: Bool
}

struct ActionBoard: Equatable {
    var groups: [(owner: String, items: [ActionItem])]
    var skipped: [String]
    var unreadableMinutes: Int

    static func == (left: ActionBoard, right: ActionBoard) -> Bool {
        left.skipped == right.skipped && left.groups.map(\.owner) == right.groups.map(\.owner)
            && left.groups.map(\.items) == right.groups.map(\.items)
    }

    var total: Int { groups.reduce(0) { $0 + $1.items.count } }
}

/// The action board, read from the structured minutes beside each meeting rather than parsed back
/// out of the minutes prose.
///
/// Measured on this Mac: 18 MoM.json files hold 135 actions, of which 68 carry no target at all, 64
/// state one in free text ("after the pilot") and only 3 are date-shaped. So there is deliberately
/// no "overdue" filter here — three dates across every meeting on this machine is not a filter, it
/// is a guess. `status` is the honest grouping the schema actually offers.
enum ActionBoardLoader {
    static let unassigned = "Unassigned"

    static func owner(_ raw: Any?) -> String {
        let text = ((raw as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? unassigned : text
    }

    static func text(_ raw: Any?) -> String {
        ((raw as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Minutes beside the note's own minutes file, which is where the generator wrote them.
    static func minutesFile(for note: MeetingNote) -> URL? {
        guard let source = note.sourceText else { return nil }
        return URL(fileURLWithPath: source).standardizedFileURL.deletingLastPathComponent().appendingPathComponent("MoM.json")
    }

    static func load(_ notes: [MeetingNote]) -> ActionBoard {
        // One set of actions per minutes file. The list shows one row per recording, but the store can
        // still hold several records for the same minutes until the migration runs, and each of them
        // adds the very same actions: measured with two records over one MoM.json, the board reported
        // the same action twice and told its owner they had twice the work.
        var keepers: [String: MeetingNote] = [:]
        for note in notes {
            guard let file = minutesFile(for: note) else { continue }
            if let held = keepers[file.path], held.updated >= note.updated { continue }
            keepers[file.path] = note
        }
        var items: [ActionItem] = []
        var skipped: [String] = []
        for note in keepers.values.sorted(by: { $0.updated > $1.updated }) {
            guard let file = minutesFile(for: note) else { continue }
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let actions = object["actions"] as? [[String: Any]] else {
                // A damaged minutes file is named, not silently dropped: a board that quietly shows
                // fewer actions than the meetings produced is worse than one that admits a gap.
                skipped.append(note.title.isEmpty ? file.lastPathComponent : note.title)
                continue
            }
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let stale = note.updated.timeIntervalSince(written) > 1
            for action in actions {
                let deliverable = text(action["deliverable"])
                guard !deliverable.isEmpty else { continue }
                items.append(ActionItem(noteID: note.id, meeting: note.title, owner: owner(action["owner"]),
                                        title: text(action["title"]), deliverable: deliverable, target: text(action["target"]),
                                        status: text(action["status"]), possiblyStale: stale))
            }
        }
        return ActionBoard(groups: grouped(items), skipped: skipped, unreadableMinutes: skipped.count)
    }

    /// Owners in alphabetical order, and whoever was never given a name last, because the unassigned
    /// pile is the part nobody wants to see first.
    static func grouped(_ items: [ActionItem]) -> [(owner: String, items: [ActionItem])] {
        let byOwner = Dictionary(grouping: items) { $0.owner }
        let named = byOwner.keys.filter { $0 != unassigned }.sorted()
        var groups = named.map { (owner: $0, items: byOwner[$0] ?? []) }
        if let loose = byOwner[unassigned], !loose.isEmpty { groups.append((unassigned, loose)) }
        return groups
    }

    static func filter(_ board: ActionBoard, _ query: String) -> ActionBoard {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return board }
        let kept = board.groups.map { group -> (owner: String, items: [ActionItem]) in
            (owner: group.owner, items: group.items.filter {
                $0.owner.lowercased().contains(needle) || $0.deliverable.lowercased().contains(needle)
                    || $0.meeting.lowercased().contains(needle) || $0.status.lowercased().contains(needle)
            })
        }.filter { !$0.items.isEmpty }
        return ActionBoard(groups: kept, skipped: board.skipped, unreadableMinutes: board.unreadableMinutes)
    }

    static func json(_ board: ActionBoard) -> Data {
        let payload: [String: Any] = [
            "groups": board.groups.map { group in
                ["owner": group.owner, "items": group.items.map { item in
                    ["noteID": item.noteID, "meeting": item.meeting, "deliverable": item.deliverable,
                     "target": item.target, "status": item.status, "possiblyStale": item.possiblyStale]
                }]
            },
            "skipped": board.skipped, "actions": board.total, "unreadableMinutes": board.unreadableMinutes,
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])) ?? Data()
    }
}

/// A top-down canvas, so the board grows downward the way a list does instead of upward from the
/// bottom edge like a plain NSView.
final class FlippedBoardCanvas: NSView {
    override var isFlipped: Bool { true }
}

private extension NSPasteboard.PasteboardType { static let card = Self("local.thaisight.meetrecorder.card") }

/// One card. Click or Return opens it, dragging moves it, dropping it on a card of its own column merges the two.
final class CardView: NSView, NSDraggingSource {
    let card: Card
    weak var board: BoardView?
    private var target = false { didSet { paint() } }

    init(_ card: Card, board: BoardView) {
        self.card = card; self.board = board
        super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = 8; paint()
        let title = Theme.label(card.title, lines: 3); title.cell?.truncatesLastVisibleLine = true; title.toolTip = card.title
        var facts = [Theme.label(card.owner ?? "No owner", size: 11, color: card.owner == nil ? Theme.color("warning") : Theme.muted)]
        if let due = card.due { facts.append(Theme.label(due, size: 11, color: Theme.muted)) }
        if let issue = card.issue { facts.append(Theme.label("#" + (issue.url.split(separator: "/").last ?? "") + (issue.open ? "" : " closed"), size: 11, color: Theme.muted, role: "mono")) }
        facts.first?.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let content = Theme.stack([title, Theme.stack(facts, spacing: 12)], vertical: true, spacing: 6)
        Theme.pin(content, in: self, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        registerForDraggedTypes([.card])
        setAccessibilityElement(true); setAccessibilityRole(.button)
        setAccessibilityLabel("\(card.title), \(card.owner ?? "no owner"), \(card.column.title)")
        menu = NSMenu()
        for column in Column.allCases where column != card.column {
            let item = menu!.addItem(withTitle: "Move to " + column.title, action: #selector(moveFromMenu(_:)), keyEquivalent: ""); item.target = self; item.representedObject = column.rawValue
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func paint() {
        let selected = board?.selected == card.id
        layer?.backgroundColor = Theme.color(selected ? "selection" : "panel").cgColor
        layer?.borderColor = (target ? Theme.accent : Theme.color("focus")).cgColor
        layer?.borderWidth = target || window?.firstResponder === self ? 2 : 0
    }
    @objc private func moveFromMenu(_ item: NSMenuItem) { board?.move(card.id, to: Column(rawValue: item.representedObject as! String)!) }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { self.paint() }; return true }
    override func resignFirstResponder() -> Bool { DispatchQueue.main.async { self.paint() }; return true }
    override func keyDown(with event: NSEvent) { [36, 49].contains(event.keyCode) ? open() : super.keyDown(with: event) }
    override func accessibilityPerformPress() -> Bool { open(); return true }
    private func open() { board?.select(card.id) }
    override func mouseUp(with event: NSEvent) { open() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        let item = NSPasteboardItem(); item.setString(card.id, forType: .card)
        let drag = NSDraggingItem(pasteboardWriter: item)
        if let image = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: image); let picture = NSImage(size: bounds.size); picture.addRepresentation(image)
            drag.setDraggingFrame(bounds, contents: picture)
        }
        beginDraggingSession(with: [drag], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }
    private func dropped(_ info: NSDraggingInfo) -> String? { info.draggingPasteboard.string(forType: .card).flatMap { $0 == card.id ? nil : $0 } }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let id = dropped(info) else { return [] }
        target = board?.column(of: id) == card.column; return .move
    }
    override func draggingExited(_ info: NSDraggingInfo?) { target = false }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        target = false; guard let id = dropped(info) else { return false }
        if board?.column(of: id) == card.column { board?.merge(id, into: card.id) } else { board?.move(id, to: card.column) }
        return true
    }
}

final class ColumnView: NSView {
    let column: Column
    weak var board: BoardView?
    let heading = Theme.label("", size: 12, color: Theme.muted)
    let rows = Theme.stack([], vertical: true, spacing: 8)
    private let canvas = FlippedBoardCanvas()

    init(_ column: Column, board: BoardView?) {
        self.column = column; self.board = board
        super.init(frame: .zero); wantsLayer = true; layer?.cornerRadius = 10
        let scroll = NSScrollView(); scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        canvas.translatesAutoresizingMaskIntoConstraints = false; scroll.documentView = canvas
        Theme.pin(rows, in: canvas)
        let content = Theme.stack([heading, scroll], vertical: true, spacing: 10)
        Theme.pin(content, in: self, insets: NSEdgeInsets(top: 8, left: 0, bottom: 0, right: 0))
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalTo: content.widthAnchor), canvas.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                                     canvas.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), canvas.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor)])
        registerForDraggedTypes([.card])
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ views: [NSView], title: String) {
        heading.stringValue = title
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for view in views { rows.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true }
    }
    private func highlight(_ on: Bool) { layer?.backgroundColor = on ? Theme.color("sidebar").cgColor : nil }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { highlight(true); return .move }
    override func draggingExited(_ info: NSDraggingInfo?) { highlight(false) }
    override func draggingEnded(_ info: NSDraggingInfo) { highlight(false) }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        guard let id = info.draggingPasteboard.string(forType: .card) else { return false }
        board?.move(id, to: column); return true
    }
}

/// AppKit gives an editable field the height of one line, whatever it holds.
final class GrowingField: NSTextField {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: 300, height: 10_000)).height) }
    override func textDidChange(_ notification: Notification) { super.textDidChange(notification); _ = stringValue; invalidateIntrinsicContentSize() }
}

/// The Board mode: one work-stream at a time, what is done apart from what is not.
final class BoardView: NSView, NSTextFieldDelegate, NSSearchFieldDelegate, AVAudioPlayerDelegate {
    static let untracked = "untracked"
    let streams: WorkstreamStore, notes: NotesStore
    weak var app: AppDelegate?
    var onOpenMeeting: (String) -> Void = { _ in }

    let picker = NSPopUpButton(), search = NSSearchField(), mine = NSButton(checkboxWithTitle: "Mine", target: nil, action: nil)
    let agent = NSButton(title: "", target: nil, action: nil), more = NSPopUpButton(frame: .zero, pullsDown: true)
    let status = Theme.label("", size: 12, color: Theme.muted), acceptAll = NSButton(title: "Accept all", target: nil, action: nil), review = NSButton(title: "Review", target: nil, action: nil)
    private(set) lazy var columns = Column.allCases.map { ColumnView($0, board: self) }
    private lazy var lanes = Theme.stack(columns, spacing: 20)
    private lazy var banner = Theme.stack([status, review, acceptAll], spacing: 10)
    let side = ColumnView(.todo, board: nil)
    let empty = Theme.stack([], vertical: true, spacing: 12)

    var streamID: String? { didSet { if streamID != oldValue { selected = nil; reviewing = false; app?.defaults.set(streamID, forKey: "lastStreamID") } } }
    var stream: Workstream? { streams.streams.first { $0.id == streamID } }
    var selected: String?
    var reviewing = false
    private var showsOlder = false, message = "", failed = false, issuesRead: [String: Date] = [:]
    private var player: AVAudioPlayer?, playing: Card.Source?

    init(streams: WorkstreamStore, notes: NotesStore, app: AppDelegate) {
        self.streams = streams; self.notes = notes; self.app = app
        super.init(frame: .zero)
        streamID = app.defaults.string(forKey: "lastStreamID")
        picker.target = self; picker.action = #selector(pick); picker.isBordered = false; picker.font = Theme.font("display", size: 18); picker.setAccessibilityLabel("Work-stream")
        search.placeholderString = "Search"; search.delegate = self; mine.target = self; mine.action = #selector(rebuildNow); mine.font = Theme.font("interface", size: 12)
        for (button, action) in [(agent, #selector(askAgent)), (acceptAll, #selector(acceptEverything)), (review, #selector(toggleReview))] { Theme.button(button); button.target = self; button.action = action }
        more.isBordered = false; more.setAccessibilityLabel("Work-stream actions"); (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = Theme.stack([picker, gap, mine, search, agent, more], spacing: 12)
        lanes.distribution = .fillEqually; lanes.alignment = .top; empty.alignment = .centerX
        status.setContentHuggingPriority(.init(1), for: .horizontal)
        let body = Theme.stack([lanes, side], spacing: 28); body.alignment = .top
        let page = Theme.stack([header, banner, body], vertical: true, spacing: 14); page.detachesHiddenViews = true; body.detachesHiddenViews = true
        Theme.pin(page, in: self, insets: NSEdgeInsets(top: 16, left: 24, bottom: 0, right: 24)); addSubview(empty)
        for row in [header, banner, body] { row.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true }
        for view in columns + [side] { view.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true }
        NSLayoutConstraint.activate([
            search.widthAnchor.constraint(equalToConstant: 180), side.widthAnchor.constraint(equalToConstant: 320),
            empty.centerXAnchor.constraint(equalTo: centerXAnchor), empty.centerYAnchor.constraint(equalTo: centerYAnchor), empty.widthAnchor.constraint(lessThanOrEqualToConstant: 380)])
    }
    required init?(coder: NSCoder) { fatalError() }

    func activate() { rebuild(); app?.syncStreams(); refreshIssues() }
    func say(_ text: String, failed: Bool = false) { message = text; self.failed = failed; rebuildBanner() }
    private func edit(_ change: (inout Workstream) -> Void) {
        do { try streams.edit(streamID, change) } catch { say("Could not save. " + error.localizedDescription, failed: true) }
        rebuild()
        if stream?.pending.isEmpty == true { app?.syncStreams() }   // the next meeting waits for this one's cards
    }

    // MARK: Drawing

    @objc private func rebuildNow() { rebuild() }
    func rebuild() {
        if stream == nil, streamID != Self.untracked { streamID = streams.streams.first?.id ?? Self.untracked }
        picker.removeAllItems()
        for stream in streams.streams { picker.menu!.addItem(withTitle: stream.name, action: nil, keyEquivalent: "").representedObject = stream.id }
        if !streams.streams.isEmpty { picker.menu!.addItem(.separator()) }
        picker.menu!.addItem(withTitle: "Not tracked", action: nil, keyEquivalent: "").representedObject = Self.untracked
        picker.menu!.addItem(withTitle: "New work-stream…", action: nil, keyEquivalent: "")
        picker.selectItem(at: picker.menu!.items.firstIndex { $0.representedObject as? String == streamID } ?? 0)
        agent.title = Agent.buttonTitle
        agent.isHidden = stream == nil; mine.isHidden = stream == nil; more.isHidden = stream == nil
        more.menu = NSMenu(); more.menu!.addItem(withTitle: "", action: nil, keyEquivalent: "").image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        for (title, action) in [("New card…", #selector(newCard)), ("Repositories…", #selector(editRepos)), ("Refresh issues", #selector(refreshNow)), ("Rename…", #selector(rename)), ("Move work-stream to Trash…", #selector(deleteStream))] {
            more.menu!.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        for view in empty.arrangedSubviews { view.removeFromSuperview() }
        if let stream { rebuildColumns(stream) } else { rebuildUntracked() }
        rebuildBanner(); rebuildSide(); app?.notesController?.countWaiting()
    }

    private func shows(_ words: [String?], owner: String?) -> Bool {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        let name = app?.myName ?? ""
        return (query.isEmpty || words.contains { $0?.localizedCaseInsensitiveContains(query) == true })
            && (mine.state == .off || stream == nil || owner?.localizedCaseInsensitiveContains(name) == true)
    }
    private func rebuildColumns(_ stream: Workstream) {
        let week = Date().addingTimeInterval(-7 * 86400)
        for view in columns {
            view.isHidden = false
            let all = stream.cards.filter { $0.column == view.column && shows([$0.title, $0.detail, $0.owner, $0.due], owner: $0.owner) }
            let older = view.column == .done ? all.filter { ($0.doneAt ?? .distantPast) < week } : []
            var rows: [NSView] = all.filter { showsOlder || !older.contains($0) }.sorted { $0.doneAt ?? .distantPast > $1.doneAt ?? .distantPast }.map { CardView($0, board: self) }
            if !older.isEmpty { rows.append(link(showsOlder ? "Hide older" : "Show \(older.count) older", #selector(toggleOlder))) }
            view.show(rows, title: "\(view.column.title)  \(all.count)")
        }
        if stream.cards.isEmpty, stream.pending.isEmpty {
            columns.forEach { $0.isHidden = true }
            explain("Nothing on this board yet", app?.syncing == nil ? "Open a meeting and choose this work-stream under Track. Its actions arrive here for you to accept." : "Reading the tracked meetings now.")
        }
    }
    /// Actions of meetings in no work-stream, still read straight from their minutes.
    private func rebuildUntracked() {
        columns[1].isHidden = true; columns[2].isHidden = true
        let loose = ActionBoardLoader.load(notes.notes.filter { streams.stream(for: $0.id) == nil })
        let items = loose.groups.flatMap(\.items).filter { shows([$0.title, $0.deliverable, $0.owner, $0.meeting], owner: nil) }
        var rows: [NSView] = []
        for (id, actions) in Dictionary(grouping: items, by: \.noteID).sorted(by: { date($0.key) > date($1.key) }) {
            let track = small("Track", #selector(trackMeeting(_:))); track.identifier = .init(id)
            let title = link(actions[0].meeting, #selector(openMeeting(_:))); title.identifier = .init(id)
            let head = Theme.stack([title, Theme.label(Card.day.string(from: date(id)), size: 11, color: Theme.muted), track], spacing: 12)
            let lines = actions.map { Theme.label([$0.owner == ActionBoardLoader.unassigned ? "No owner" : $0.owner, $0.title.isEmpty ? $0.deliverable : $0.title].joined(separator: ": "), size: 12, color: Theme.muted, lines: 0) }
            let block = Theme.stack([head] + lines, vertical: true, spacing: 5); block.setCustomSpacing(8, after: head)
            lines.forEach { $0.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true }
            block.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 14, right: 0); rows.append(block)
        }
        if !loose.skipped.isEmpty { rows.append(Theme.label("Could not read the minutes of " + loose.skipped.joined(separator: ", "), size: 11, color: Theme.muted, lines: 0)) }
        columns[0].isHidden = rows.isEmpty; columns[0].show(rows, title: "Actions of meetings in no work-stream")
        if rows.isEmpty { explain(search.stringValue.isEmpty ? "No loose actions" : "Nothing matches", search.stringValue.isEmpty ? "Generate minutes for a meeting, then track it in a work-stream." : "Try fewer words.") }
    }
    private func explain(_ title: String, _ text: String) {
        let info = Theme.label(text, color: Theme.muted, lines: 0); info.alignment = .center
        for view in [Theme.label(title, size: 16, role: "display"), info] { empty.addArrangedSubview(view) }
        info.widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
    }

    /// Proposals of one meeting at a time, oldest first, because a later meeting builds on an earlier one.
    var batch: [Proposal] {
        guard let pending = stream?.pending, let first = pending.min(by: { $0.source.date < $1.source.date }) else { return [] }
        return pending.filter { $0.source.noteID == first.source.noteID }
    }
    private func rebuildBanner() {
        let batch = batch
        review.isHidden = batch.isEmpty; acceptAll.isHidden = batch.isEmpty; review.title = reviewing ? "Close review" : "Review"
        if !message.isEmpty { status.stringValue = message }
        else if let title = app?.syncing { status.stringValue = "Matching “\(title)” with this board" }
        else if let first = batch.first {
            func count(_ kind: Proposal.Kind, _ one: String, _ many: String) -> String? { let n = batch.filter { $0.kind == kind }.count; return n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
            status.stringValue = "From \(title(first.source.noteID)), \(Card.day.string(from: first.source.date)): "
                + [count(.new, "new", "new"), count(.update, "update", "updates"), count(.done, "done", "done")].compactMap { $0 }.joined(separator: ", ")
                + (first.unmatched ? ". The model could not be reached, so these were not compared with the board." : "")
        } else { status.stringValue = "" }
        status.textColor = failed && !message.isEmpty ? Theme.color("danger") : batch.isEmpty ? Theme.muted : Theme.ink
        banner.isHidden = status.stringValue.isEmpty
    }

    private func rebuildSide() {
        side.isHidden = false
        if reviewing, let stream, !batch.isEmpty { side.show(batch.map { proposal($0, stream) }, title: "Review") }
        else if let stream, let card = stream.cards.first(where: { $0.id == selected }) { side.show(inspector(card, stream), title: "") }
        else { reviewing = false; selected = nil; side.isHidden = true }
    }
    private func link(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action); button.isBordered = false; button.contentTintColor = Theme.ink
        button.font = Theme.font("body", size: 12); button.lineBreakMode = .byTruncatingTail; button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); return button
    }
    private func small(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action); Theme.button(button); button.controlSize = .small; button.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); return button
    }
    private func field(_ value: String, _ name: String, lines: Int = 1, size: CGFloat = 13) -> NSTextField {
        let field = lines == 1 ? NSTextField(string: value) : GrowingField(wrappingLabelWithString: value)
        field.isEditable = true; field.isSelectable = true; field.isBezeled = false; field.drawsBackground = false; field.font = Theme.font("body", size: size); field.textColor = Theme.ink
        field.placeholderString = name; field.identifier = .init(name); field.delegate = self; field.setAccessibilityLabel(name); return field
    }

    private func proposal(_ proposal: Proposal, _ stream: Workstream) -> NSView {
        let match = NSPopUpButton(); match.controlSize = .small; match.font = Theme.font("body", size: 11); match.identifier = .init(proposal.id); match.target = self; match.action = #selector(rematch(_:))
        match.menu!.addItem(withTitle: "New card", action: nil, keyEquivalent: "")
        for card in stream.matchable { match.menu!.addItem(withTitle: "Updates: " + card.title, action: nil, keyEquivalent: "").representedObject = card.id }
        match.selectItem(at: match.menu!.items.firstIndex { $0.representedObject as? String == proposal.card } ?? 0)
        let accept = small("Accept", #selector(acceptOne(_:))), reject = small("Skip", #selector(rejectOne(_:)))
        for button in [accept, reject] { button.identifier = .init(proposal.id) }
        let facts = [proposal.owner ?? (proposal.kind == .new ? "No owner" : nil), proposal.due].compactMap { $0 }.joined(separator: ", ")
        let kind: NSView = proposal.kind == .done ? Theme.label("Finished", size: 11, color: Theme.accent) : match
        let views = [Theme.label(proposal.title, lines: 0), Theme.label(proposal.detail, size: 12, color: Theme.muted, lines: 0), Theme.label(facts, size: 11, color: Theme.muted), kind, Theme.stack([accept, reject])]
        let block = Theme.stack(views, vertical: true, spacing: 6); block.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 14, right: 0); block.detachesHiddenViews = true
        views[2].isHidden = facts.isEmpty
        views.prefix(2).forEach { $0.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true }; match.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        return block
    }

    private func inspector(_ card: Card, _ stream: Workstream) -> [NSView] {
        func section(_ name: String, _ views: [NSView]) -> NSView {
            let block = Theme.stack([Theme.label(name, size: 11, color: Theme.muted)] + views, vertical: true, spacing: 4)
            views.forEach { $0.widthAnchor.constraint(lessThanOrEqualTo: block.widthAnchor).isActive = true }
            block.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 4, right: 0); return block
        }
        let column = NSSegmentedControl(labels: Column.allCases.map(\.title), trackingMode: .selectOne, target: self, action: #selector(moveSelected(_:)))
        column.selectedSegment = Column.allCases.firstIndex(of: card.column)!; column.font = Theme.font("interface", size: 11)
        let facts = Theme.stack([section("Owner", [field(card.owner ?? "", "Nobody yet")]), section("Due", [field(card.due ?? "", "No date said")])], spacing: 12); facts.distribution = .fillEqually
        let close = Theme.icon("xmark", "Close", self, #selector(closeSide)), gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        var views: [NSView] = [Theme.stack([column, gap, close]), field(card.title, "Title", lines: 0, size: 16), field(card.detail, "Detail", lines: 0),
                               facts]
        views.append(section("Said in", card.sources.sorted { $0.date > $1.date }.enumerated().map { _, source in
            let open = link(title(source.noteID) + ", " + Card.day.string(from: source.date), #selector(openMeeting(_:))); open.identifier = .init(source.noteID)
            guard let seconds = source.seconds, notes.notes.first(where: { $0.id == source.noteID })?.audio != nil else { return open }
            let play = Theme.icon(playing == source && player?.isPlaying == true ? "stop.fill" : "play.fill", "Play from " + Media.length(seconds), self, #selector(play(_:))); play.identifier = .init(source.noteID)
            return Theme.stack([play, open], spacing: 6)
        }))
        if let issue = card.issue {
            let open = link((issue.open ? "Open: " : "Closed: ") + issue.title, #selector(openIssue)), toggle = small(issue.open ? "Close issue" : "Reopen issue", #selector(toggleIssue)), remove = small("Unlink", #selector(unlinkIssue))
            views.append(section("Issue", [open, Theme.stack([toggle, remove])]))
        } else { views.append(section("Issue", [Theme.stack([small("Create issue…", #selector(createIssue)), small("Link existing…", #selector(linkIssue))])])) }
        let merge = NSPopUpButton(frame: .zero, pullsDown: true); merge.controlSize = .small; merge.font = Theme.font("body", size: 11); merge.addItem(withTitle: "Merge into…"); merge.target = self; merge.action = #selector(mergeSelected(_:))
        for other in stream.cards where other.id != card.id { merge.menu!.addItem(withTitle: other.title, action: nil, keyEquivalent: "").representedObject = other.id }
        var actions: [NSView] = stream.cards.count > 1 ? [merge] : []; merge.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        if let last = card.merged.last { actions.append(small("Split off “\(last.title)”", #selector(split))) }
        actions.append(small("Delete…", #selector(deleteCard)))
        let end = NSView(); end.setContentHuggingPriority(.init(1), for: .horizontal)
        views += [Theme.stack(actions + [end]), section("History", card.history.reversed().map { Theme.label($0, size: 11, color: Theme.muted, lines: 0) })]
        return views
    }
    private func title(_ noteID: String) -> String { notes.notes.first { $0.id == noteID }?.title ?? "a deleted meeting" }
    private func date(_ noteID: String) -> Date { notes.notes.first { $0.id == noteID }.map { $0.audioStart ?? $0.created } ?? .distantPast }

    // MARK: Cards

    func column(of id: String) -> Column? { stream?.cards.first { $0.id == id }?.column }
    func select(_ id: String) { window?.makeFirstResponder(nil); selected = selected == id ? nil : id; reviewing = false; rebuild() }
    func merge(_ id: String, into target: String) { selected = target; edit { $0.merge(id, into: target) } }
    func move(_ id: String, to column: Column) {
        guard let card = stream?.cards.first(where: { $0.id == id }), card.column != column else { return }
        edit { $0.move(id, to: column) }
        // Closing an issue is seen by other people, so the board asks instead of following the card.
        guard let issue = card.issue, issue.open == (column == .done), column == .done || card.column == .done else { return }
        Theme.prompt(issue.open ? "Close the issue too?" : "Reopen the issue too?", issue.title + "\n" + issue.url, value: nil, button: issue.open ? "Close issue" : "Reopen issue", in: window) { [weak self] _ in self?.setIssue(id, open: !issue.open) }
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field !== search, let id = selected else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), name = field.identifier?.rawValue
        guard let before = stream?.cards.first(where: { $0.id == id }) else { return }
        var card = before
        switch name {
        case "Title": if !text.isEmpty { card.title = text }
        case "Detail": card.detail = text
        case "Nobody yet": card.owner = text.isEmpty ? nil : text
        default: card.due = text.isEmpty ? nil : text
        }
        guard card != before else { return }
        do { try streams.edit(streamID) { if let i = $0.index(id) { $0.cards[i] = card } } } catch { say("Could not save. " + error.localizedDescription, failed: true) }
        if let stream { rebuildColumns(stream) }   // the inspector keeps the field the person moved to
    }
    func controlTextDidChange(_ notification: Notification) { if notification.object as? NSSearchField === search { rebuild() } }
    @objc private func toggleOlder() { showsOlder.toggle(); rebuild() }
    @objc private func closeSide() { selected = nil; rebuild() }
    @objc private func moveSelected(_ sender: NSSegmentedControl) { if let selected { move(selected, to: Column.allCases[sender.selectedSegment]) } }
    @objc private func mergeSelected(_ sender: NSPopUpButton) { if let selected, let target = sender.selectedItem?.representedObject as? String { merge(selected, into: target) } }
    @objc private func split() { if let selected { edit { $0.unmerge(selected) } } }
    @objc private func deleteCard() {
        guard let selected, let card = stream?.cards.first(where: { $0.id == selected }) else { return }
        Theme.prompt("Delete “\(card.title)”?", "Its linked issue stays as it is.", value: nil, button: "Delete", in: window) { [weak self] _ in self?.edit { $0.cards.removeAll { $0.id == selected } } }
    }
    @objc private func newCard() {
        Theme.prompt("New card", button: "Add", in: window) { [weak self] title in
            self?.edit { stream in stream.cards.append(Card(id: "c\(stream.nextCard)", title: title, detail: "")); stream.nextCard += 1 }
        }
    }
    @objc private func play(_ sender: NSButton) {
        let source = stream?.cards.first { $0.id == selected }?.sources.first { $0.noteID == sender.identifier?.rawValue }
        let stopping = player?.isPlaying == true && playing == source
        player?.stop(); player = nil; playing = source
        if !stopping, let source, let path = notes.notes.first(where: { $0.id == source.noteID })?.audio {
            do { player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)); player!.delegate = self; player!.currentTime = source.seconds ?? 0; player!.play() }
            catch { say("The recording could not be played. " + error.localizedDescription, failed: true) }
        }
        rebuildSide()
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { rebuildSide() }

    // MARK: Proposals

    @objc private func toggleReview() { reviewing.toggle(); rebuild() }
    @objc private func acceptEverything() { let ids = batch.map(\.id); edit { stream in ids.forEach { stream.accept($0) } } }
    @objc private func acceptOne(_ sender: NSButton) { edit { $0.accept(sender.identifier!.rawValue) } }
    @objc private func rejectOne(_ sender: NSButton) { edit { stream in stream.pending.removeAll { $0.id == sender.identifier!.rawValue } } }
    @objc private func rematch(_ sender: NSPopUpButton) {
        let card = sender.selectedItem?.representedObject as? String
        edit { stream in
            guard let i = stream.pending.firstIndex(where: { $0.id == sender.identifier!.rawValue }) else { return }
            stream.pending[i].card = card; stream.pending[i].kind = card == nil ? .new : .update
        }
    }

    // MARK: Streams and meetings

    @objc private func pick() {
        guard let id = picker.selectedItem?.representedObject as? String else { newStream { [weak self] id in self?.streamID = id }; return }
        streamID = id; message = ""; rebuild(); refreshIssues()
    }
    private func newStream(_ then: @escaping (String) -> Void) {
        rebuild()
        Theme.prompt("New work-stream", "A name for the work these meetings share.", button: "Create", in: window) { [weak self] name in
            guard let self else { return }
            do { then(try self.streams.create(name).id) } catch { self.say(error.localizedDescription, failed: true) }
            self.rebuild()
        }
    }
    @objc private func trackMeeting(_ sender: NSButton) {
        let id = sender.identifier!.rawValue, menu = NSMenu()
        for stream in streams.streams { let item = menu.addItem(withTitle: stream.name, action: #selector(trackInto(_:)), keyEquivalent: ""); item.target = self; item.representedObject = [id, stream.id] }
        if !streams.streams.isEmpty { menu.addItem(.separator()) }
        let new = menu.addItem(withTitle: "New work-stream…", action: #selector(trackInto(_:)), keyEquivalent: ""); new.target = self; new.representedObject = [id]
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }
    @objc private func trackInto(_ item: NSMenuItem) {
        let ids = item.representedObject as! [String]
        let track = { [weak self] (stream: String) in self?.streamID = stream; self?.app?.track(ids[0], in: self?.stream); self?.rebuild() }
        if ids.count == 2 { track(ids[1]) } else { newStream(track) }
    }
    @objc private func openMeeting(_ sender: NSButton) { onOpenMeeting(sender.identifier!.rawValue) }
    @objc private func askAgent() { if let stream { app?.askInAgent(stream: stream) } }
    @objc private func rename() { Theme.prompt("Rename work-stream", value: stream?.name, button: "Rename", in: window) { [weak self] name in self?.edit { $0.name = name } } }
    @objc private func deleteStream() {
        guard let stream else { return }
        Theme.prompt("Move “\(stream.name)” to the Trash?", "Its \(stream.cards.count) cards go with it. Meetings and issues stay.", value: nil, button: "Move to Trash", in: window) { [weak self] _ in
            do { try self?.streams.delete(stream.id) } catch { self?.say(error.localizedDescription, failed: true) }
            self?.rebuild()
        }
    }
    @objc private func editRepos() {
        Theme.prompt("Repositories", "GitHub or GitLab addresses, separated by spaces. The app uses your gh and glab sign-in.", value: stream?.repos.joined(separator: " ") ?? "", button: "Save", in: window) { [weak self] text in
            let words = text.split(whereSeparator: { " ,\n".contains($0) }).map(String.init), wrong = words.filter { IssueRef($0)?.number != nil || IssueRef($0) == nil }
            if wrong.isEmpty { self?.edit { $0.repos = words } } else { self?.say("Not a repository address: " + wrong.joined(separator: ", "), failed: true) }
        }
    }

    // MARK: Issues

    private func remote(_ doing: String, _ work: @escaping () async throws -> Void) {
        say(doing)
        Task { @MainActor in do { try await work(); say("") } catch { say(error.localizedDescription, failed: true) } }
    }
    private func setIssue(_ id: String, open: Bool) {
        let stream = streamID
        guard let url = self.stream?.cards.first(where: { $0.id == id })?.issue?.url, let ref = IssueRef(url) else { return }
        remote(open ? "Reopening the issue" : "Closing the issue") { [weak self] in
            try await ref.setOpen(open)
            try self?.streams.edit(stream) { if let i = $0.index(id) { $0.cards[i].issue?.open = open; $0.cards[i].log(open ? "Issue reopened" : "Issue closed") } }
            self?.rebuild()
        }
    }
    /// Links the issue `work` returns to the card, and remembers its repository for the next one.
    private func attach(_ doing: String, _ ref: IssueRef, _ work: @escaping () async throws -> LinkedIssue) {
        guard let id = selected else { return }; let stream = streamID
        remote(doing) { [weak self] in
            let issue = try await work()
            try self?.streams.edit(stream) { board in
                board.refresh(id, issue)
                if !board.repos.contains(where: { IssueRef($0)?.project == ref.project }) { board.repos.append("https://\(ref.host)/\(ref.project)") }
            }
            self?.rebuild()
        }
    }
    @objc private func linkIssue() {
        Theme.prompt("Link an issue", stream?.repos.isEmpty == false ? "An address, or #12 in \(stream!.repos[0])." : "The issue's address on GitHub or GitLab.", button: "Link", in: window) { [weak self] text in
            guard let self, let ref = IssueRef(text, repos: self.stream?.repos ?? []), ref.number != nil else { self?.say("That is not an issue address.", failed: true); return }
            self.attach("Reading the issue", ref) { try await ref.fetch() }
        }
    }
    @objc private func createIssue() {
        guard let card = stream?.cards.first(where: { $0.id == selected }) else { return }
        let body = card.detail + (card.due.map { "\n\nDue: " + $0 } ?? "")
        Theme.prompt("Create “\(card.title)”", "This text is published to the repository:\n\n\(body)", value: stream?.repos.first ?? "https://github.com/", button: "Create issue", in: window) { [weak self] repo in
            guard let ref = IssueRef(repo), ref.number == nil else { self?.say("That is not a repository address.", failed: true); return }
            self?.attach("Creating the issue", ref) { try await ref.create(title: card.title, body: body) }
        }
    }
    @objc private func toggleIssue() { if let selected, let issue = stream?.cards.first(where: { $0.id == selected })?.issue { setIssue(selected, open: !issue.open) } }
    @objc private func unlinkIssue() { if let selected { edit { if let i = $0.index(selected) { $0.cards[i].issue = nil } } } }
    @objc private func openIssue() { if let url = stream?.cards.first(where: { $0.id == selected })?.issue.flatMap({ URL(string: $0.url) }) { NSWorkspace.shared.open(url) } }
    @objc private func refreshNow() { issuesRead = [:]; refreshIssues() }
    func refreshIssues() {
        let linked = stream?.cards.compactMap { card in card.issue.flatMap { IssueRef($0.url) }.map { (card.id, $0) } } ?? [], stream = streamID
        guard let stream, !linked.isEmpty, (issuesRead[stream] ?? .distantPast).timeIntervalSinceNow < -60 else { return }
        issuesRead[stream] = Date()
        remote("Reading \(linked.count) issue\(linked.count == 1 ? "" : "s")") { [weak self] in
            for (id, ref) in linked { let issue = try await ref.fetch(); try self?.streams.edit(stream) { $0.refresh(id, issue) } }
            self?.rebuild()
        }
    }
}

func actionBoardDump(notesDir: URL) throws {
    let store = try NotesStore(root: notesDir)
    FileHandle.standardOutput.write(ActionBoardLoader.json(ActionBoardLoader.load(store.notes)))
}

func actionBoardSelfTest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-board-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try NotesStore(root: root)

    func meeting(_ title: String, minutes: String?, actions: String?, editedAfter: Bool = false) throws -> MeetingNote {
        let id = try store.newNote()
        var note = store.notes.first(where: { $0.id == id })!
        note.title = title
        if let minutes {
            let folder = root.appendingPathComponent("Minutes-" + title)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let text = folder.appendingPathComponent("MoM.txt")
            try "minutes".write(to: text, atomically: true, encoding: .utf8)
            note.sourceText = text.path
            if let actions {
                let file = folder.appendingPathComponent("MoM.json")
                try actions.write(to: file, atomically: true, encoding: .utf8)
                if editedAfter {
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: file.path)
                    note.updated = Date(timeIntervalSince1970: 4_000)
                }
            }
        }
        try store.save(note)
        return note
    }
    let agreed = #"{"actions":[{"owner":"Nid","deliverable":"Send the pilot plan","target":"Friday","status":"agreed","evidence":"x"},{"owner":null,"deliverable":"Book the room","target":null,"status":"confirm","evidence":"y"}]}"#
    try meeting("Pilot", minutes: "yes", actions: agreed)
    try meeting("Vendor", minutes: "yes", actions: #"{"actions":[{"owner":"Ann","deliverable":"Price the tier","target":null,"status":"proposed","evidence":"z"}]}"#)
    try meeting("Damaged", minutes: "yes", actions: "{ not json")
    try meeting("Edited", minutes: "yes", actions: agreed, editedAfter: true)
    _ = try meeting("No minutes yet", minutes: nil, actions: nil)

    let board = ActionBoardLoader.load(store.notes)
    guard board.total == 5 else { throw RecorderError.message("expected 5 actions (2 Pilot + 1 Vendor + 2 Edited), found \(board.total)") }
    guard board.skipped == ["Damaged"], board.unreadableMinutes == 1 else { throw RecorderError.message("a damaged minutes file was not counted: \(board.skipped)") }
    guard board.groups.map(\.owner) == ["Ann", "Nid", ActionBoardLoader.unassigned] else { throw RecorderError.message("owners are not alphabetical with unassigned last") }
    let stale = board.groups.flatMap(\.items).filter(\.possiblyStale)
    guard stale.count == 2, Set(stale.map(\.meeting)) == ["Edited"] else { throw RecorderError.message("a meeting edited after its minutes was not marked stale") }

    let narrowed = ActionBoardLoader.filter(board, "price the tier")
    guard narrowed.total == 1, narrowed.groups.map(\.owner) == ["Ann"] else { throw RecorderError.message("the board filter does not narrow to the deliverable") }
    let shared = ActionBoardLoader.filter(board, "pilot plan")
    guard shared.total == 2, shared.groups.map(\.owner) == ["Nid"] else { throw RecorderError.message("the filter did not keep both meetings saying the same thing") }
    guard ActionBoardLoader.filter(board, "  ").total == board.total else { throw RecorderError.message("an empty filter dropped actions") }
    guard ActionBoardLoader.filter(board, "vendor").groups.flatMap(\.items).allSatisfy({ $0.meeting == "Vendor" }) else { throw RecorderError.message("the filter does not match the meeting title") }
    print("PASS: actions read from MoM.json, owners grouped with unassigned last, damaged files counted, later edits marked possibly stale")
}

/// Walks the real board through every state inside `--ui-self-test`.
func boardWalk(_ workspace: NotesController, snapshot: (String) throws -> Void) throws {
    func check(_ condition: Bool, _ message: String) throws { if !condition { throw RecorderError.message("board: " + message) } }
    let board = workspace.board, streams = workspace.streams, meeting = workspace.store.notes[0].id
    board.streamID = BoardView.untracked; board.rebuild(); try check(!board.columns[0].rows.arrangedSubviews.isEmpty, "untracked actions are not listed")
    try snapshot("board-untracked")
    board.streamID = try streams.create("Blue Kite").id
    board.rebuild(); try check(!board.empty.arrangedSubviews.isEmpty, "an empty stream explains nothing"); try snapshot("board-empty")
    let source = Card.Source(noteID: meeting, date: Date(timeIntervalSinceNow: -86400), evidence: "[00:15:00-00:18:00]")
    let work: [(String, String, String?, String?)] = [("ส่งแผน pilot ให้ Acme", "ส่งแผน pilot ฉบับแก้ไขให้ทีม Acme ตรวจก่อนประชุมรอบหน้า", "Model", "Friday"), ("Confirm the SLA for Northwind and Contoso", "Draft the SLA terms.", nil, nil),
        ("Rerun the handwriting accuracy test with the agreed answer key and method", "Use the agreed answer key.", "Model", "After the pilot"), ("Price the second storage tier", "Compare three vendors.", "Somchai", "18 Dec"), ("Book the review room", "For eight people.", "Nid", nil)]
    try streams.edit(board.streamID) { stream in
        stream.repos = ["https://github.com/acme/blue-kite"]
        stream.propose(work.map { ["title": $0.0, "deliverable": $0.1, "owner": $0.2 as Any, "target": $0.3 as Any, "evidence": source.evidence] }, from: source, reply: [:])
        for proposal in stream.pending { stream.accept(proposal.id) }
        stream.move("c3", to: .doing); stream.move("c5", to: .done)
        stream.refresh("c3", LinkedIssue(url: "https://github.com/acme/blue-kite/issues/42", title: "Accuracy rerun", open: true, text: "Use the agreed key."))
    }
    board.rebuild(); try check(board.columns.map { $0.rows.arrangedSubviews.count } == [3, 1, 1], "cards are in the wrong columns"); try snapshot("board")
    board.mine.state = .on; board.rebuild(); try check(board.columns.map { $0.rows.arrangedSubviews.count } == [1, 1, 0], "Mine shows other people's cards"); board.mine.state = .off
    board.select("c3"); try check(!board.side.isHidden && board.side.rows.arrangedSubviews.count > 5, "the inspector did not open"); try snapshot("board-card")
    try streams.edit(board.streamID) { $0.propose([["title": "Publish the price list", "deliverable": "Send the approved tier prices to Acme."], ["deliverable": "ส่งแผน pilot พร้อมงบ", "target": "Monday"]],
        from: .init(noteID: "later", date: Date(), evidence: ""), reply: ["items": [["action": 1, "title": "x", "card": "c1"]], "finished": [["card": "c4", "reason": "Prices were approved."]]]) }
    board.selected = nil; board.reviewing = true; board.rebuild()
    try check(board.batch.map(\.kind) == [.new, .update, .done] && board.status.stringValue.contains("1 new, 1 update, 1 done"), "the banner says “\(board.status.stringValue)”"); try snapshot("board-review")
    try check(workspace.mode.label(forSegment: 1) == "Board (3)", "the switch does not count the proposals")
    board.acceptAll.performClick(nil)
    try check(board.batch.isEmpty && board.stream?.cards.count == 6 && board.column(of: "c4") == .done, "Accept all did not reach the board")
    board.merge("c6", into: "c4"); try check(board.stream?.cards.count == 5, "the merge left both cards")
}
