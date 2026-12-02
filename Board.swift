import Cocoa

/// One structured action from a meeting's MoM.json, with the meeting it came from.
struct ActionItem: Equatable {
    let noteID: String
    let meeting: String
    let owner: String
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
                                        deliverable: deliverable, target: text(action["target"]),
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

    /// Rows for the board view: an owner heading, then one row per action.
    static func rows(_ board: ActionBoard) -> [String] {
        var lines: [String] = []
        for group in board.groups {
            lines.append(group.owner)
            for item in group.items {
                lines.append([item.status, item.deliverable, item.meeting, item.possiblyStale ? "possibly stale" : ""]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
            }
        }
        return lines
    }
}

/// A top-down canvas, so the board grows downward the way a list does instead of upward from the
/// bottom edge like a plain NSView.
final class FlippedBoardCanvas: NSView {
    override var isFlipped: Bool { true }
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
    guard ActionBoardLoader.rows(board).first == "Ann" else { throw RecorderError.message("the board does not lead with an owner heading") }

    let narrowed = ActionBoardLoader.filter(board, "price the tier")
    guard narrowed.total == 1, narrowed.groups.map(\.owner) == ["Ann"] else { throw RecorderError.message("the board filter does not narrow to the deliverable") }
    let shared = ActionBoardLoader.filter(board, "pilot plan")
    guard shared.total == 2, shared.groups.map(\.owner) == ["Nid"] else { throw RecorderError.message("the filter did not keep both meetings saying the same thing") }
    guard ActionBoardLoader.filter(board, "  ").total == board.total else { throw RecorderError.message("an empty filter dropped actions") }
    guard ActionBoardLoader.filter(board, "vendor").groups.flatMap(\.items).allSatisfy({ $0.meeting == "Vendor" }) else { throw RecorderError.message("the filter does not match the meeting title") }
    print("PASS: actions read from MoM.json, owners grouped with unassigned last, damaged files counted, later edits marked possibly stale")
}
