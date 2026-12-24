import Foundation

enum Column: String, Codable, CaseIterable {
    case todo, doing, done
    var title: String { ["To do", "Doing", "Done"][Self.allCases.firstIndex(of: self)!] }
}

struct LinkedIssue: Codable, Equatable {
    var url: String, title: String, open: Bool
    /// Description and latest comments, kept so Generate MoM, Ask and the agent can read them offline.
    var text: String
}

/// One piece of work. The app owns it: MoM.json is rewritten on every generation, this is not.
struct Card: Codable, Equatable {
    struct Source: Codable, Equatable {
        var noteID: String, date: Date, evidence: String
        /// Where in the recording it was said. The minutes write "[00:15:00-00:18:00]" or "15:00-18:00".
        var seconds: Double? {
            guard let range = evidence.range(of: #"\d{1,2}(:\d{2}){1,2}"#, options: .regularExpression) else { return nil }
            return evidence[range].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
        }
    }
    var id: String, title: String, detail: String
    var owner: String?, due: String?
    var column = Column.todo
    var doneAt: Date?
    var sources: [Source] = []
    var history: [String] = []
    var issue: LinkedIssue?
    /// Cards folded into this one, whole, so a wrong merge can be undone.
    var merged: [Card] = []

    mutating func log(_ line: String) { history.append(Self.day.string(from: Date()) + "  " + line) }
    static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "d MMM"; return f }()
}

/// What a meeting would change. Nothing reaches the board until the person accepts it.
struct Proposal: Codable, Equatable {
    enum Kind: String, Codable { case new, update, done }
    var id = UUID().uuidString
    var kind: Kind
    var card: String?
    var title: String, detail: String
    var owner: String?, due: String?
    var source: Card.Source
    /// The match request failed, so work already on the board may be proposed again.
    var unmatched = false
}

struct Workstream: Codable {
    var id = UUID().uuidString
    var name: String
    var meetings: [String] = []
    /// Which minutes file each meeting was last matched from; a newer one is matched again.
    var synced: [String: String] = [:]
    var repos: [String] = []
    var cards: [Card] = []
    var pending: [Proposal] = []
    var nextCard = 1

    init(name: String) { self.name = name }
    func index(_ card: String?) -> Int? { cards.firstIndex { $0.id == card } }

    /// Cards a new meeting may be talking about: everything open, and what was finished lately.
    var matchable: [Card] {
        cards.filter { $0.column != .done || ($0.doneAt ?? .distantPast) > Date().addingTimeInterval(-60 * 86400) }.suffix(80)
    }

    /// Replaces what this meeting proposed before. `reply` is the checked answer from mom_pipeline.py,
    /// nil when it could not be reached.
    mutating func propose(_ actions: [[String: Any]], from source: Card.Source, reply: [String: Any]?) {
        func text(_ value: Any?) -> String { ((value as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let items = Dictionary((reply?["items"] as? [[String: Any]] ?? []).compactMap { item in (item["action"] as? Int).map { ($0, item) } }) { first, _ in first }
        pending.removeAll { $0.source.noteID == source.noteID }
        for (number, action) in actions.enumerated() {
            let detail = text(action["deliverable"]); guard !detail.isEmpty else { continue }
            let owner = text(action["owner"]), due = text(action["target"])
            var proposal = Proposal(kind: .new, title: "", detail: detail, owner: owner.isEmpty ? nil : owner, due: due.isEmpty ? nil : due,
                                    source: .init(noteID: source.noteID, date: source.date, evidence: text(action["evidence"])), unmatched: reply == nil)
            proposal.title = [text(items[number]?["title"]), text(action["title"])].first { !$0.isEmpty } ?? Self.shorten(detail)
            if let match = index(items[number]?["card"] as? String) {
                let card = cards[match]
                // Regenerating minutes rewords the same action; only a new owner or date is news.
                if card.sources.contains(where: { $0.noteID == source.noteID }), proposal.owner == nil || proposal.owner == card.owner,
                   proposal.due == nil || proposal.due == card.due { continue }
                proposal.kind = .update; proposal.card = card.id; proposal.title = card.title
            }
            pending.append(proposal)
        }
        for entry in reply?["finished"] as? [[String: Any]] ?? [] {
            guard let match = index(entry["card"] as? String), cards[match].column != .done else { continue }
            pending.append(Proposal(kind: .done, card: cards[match].id, title: cards[match].title, detail: text(entry["reason"]), source: source))
        }
    }
    static func shorten(_ text: String) -> String {
        let words = text.split(separator: " ")
        let short = words.prefix(7).joined(separator: " ")
        return short.count > 60 ? String(short.prefix(57)) + "…" : words.count > 7 ? short + "…" : short
    }

    mutating func accept(_ id: String) {
        guard let position = pending.firstIndex(where: { $0.id == id }) else { return }
        let proposal = pending.remove(at: position)
        guard proposal.kind != .new, let i = index(proposal.card) else {
            // A card deleted while its update was waiting comes back as new work; a finished one does not.
            guard proposal.kind != .done else { return }
            var card = Card(id: "c\(nextCard)", title: proposal.title, detail: proposal.detail, owner: proposal.owner, due: proposal.due, sources: [proposal.source])
            nextCard += 1; card.log("Added from a meeting"); cards.append(card); return
        }
        // An older meeting tracked late adds its evidence but does not overwrite newer facts.
        let newest = proposal.source.date >= cards[i].sources.map(\.date).max() ?? .distantPast
        if let same = cards[i].sources.firstIndex(where: { $0.noteID == proposal.source.noteID }) { cards[i].sources[same] = proposal.source }
        else { cards[i].sources.append(proposal.source) }
        if proposal.kind == .done { move(cards[i].id, to: .done, because: "a meeting said it is finished"); return }
        guard newest else { cards[i].log("Also mentioned in an earlier meeting"); return }
        cards[i].detail = proposal.detail
        if let owner = proposal.owner { cards[i].owner = owner }
        if let due = proposal.due { cards[i].due = due }
        cards[i].log("Updated from a meeting")
        if cards[i].column == .done, proposal.source.date > cards[i].doneAt ?? .distantPast { move(cards[i].id, to: .todo, because: "a later meeting raised it again") }
    }

    mutating func move(_ id: String, to column: Column, because reason: String? = nil) {
        guard let i = index(id), cards[i].column != column else { return }
        cards[i].column = column; cards[i].doneAt = column == .done ? Date() : nil
        cards[i].log(column.title + (reason.map { ", " + $0 } ?? ""))
    }

    mutating func merge(_ id: String, into target: String) {
        guard id != target, let from = index(id) else { return }
        let card = cards.remove(at: from)
        guard let to = index(target) else { cards.insert(card, at: from); return }
        cards[to].sources += card.sources.filter { source in !cards[to].sources.contains { $0.noteID == source.noteID } }
        cards[to].owner = cards[to].owner ?? card.owner; cards[to].due = cards[to].due ?? card.due; cards[to].issue = cards[to].issue ?? card.issue
        cards[to].merged.append(card); cards[to].log("Merged “\(card.title)”")
        for i in pending.indices where pending[i].card == id { pending[i].card = target }
    }
    mutating func unmerge(_ id: String) {
        guard let i = index(id), let card = cards[i].merged.popLast() else { return }
        let kept = cards[i].merged.flatMap(\.sources).map(\.noteID)
        cards[i].sources.removeAll { source in card.sources.contains(source) && !kept.contains(source.noteID) }
        if cards[i].issue?.url == card.issue?.url { cards[i].issue = nil }
        cards[i].log("Split off “\(card.title)”"); cards.append(card)
    }

    /// Records what the tracker says now and follows it when it changed since last time.
    mutating func refresh(_ id: String, _ issue: LinkedIssue) {
        guard let i = index(id) else { return }
        let was = cards[i].issue; cards[i].issue = issue
        if was == nil { cards[i].log("Linked " + issue.url) }
        if was?.open != false, !issue.open { move(id, to: .done, because: "its issue was closed") }
        if was?.open == false, issue.open, cards[i].column == .done { move(id, to: .doing, because: "its issue was reopened") }
    }

    /// The board in words, for the minutes prompt, Ask and the agent.
    var context: String {
        "Work-stream: \(name)\n" + cards.filter { $0.column != .done || $0.issue != nil }.map { card in
            "- [\(card.column.title)] \(card.title). \(card.detail) Owner: \(card.owner ?? "none"). Due: \(card.due ?? "none")."
                + (card.issue.map { "\n  Issue \($0.url) (\($0.open ? "open" : "closed")) \($0.title)\n  " + $0.text.prefix(1500).replacingOccurrences(of: "\n", with: "\n  ") } ?? "")
        }.joined(separator: "\n")
    }
}

final class WorkstreamStore {
    let root: URL
    private(set) var streams: [Workstream] = []
    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        streams = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(Workstream.self, from: Data(contentsOf: $0)) }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }
    private func file(_ id: String) -> URL { root.appendingPathComponent(id + ".json") }
    func stream(for noteID: String) -> Workstream? { streams.first { $0.meetings.contains(noteID) } }
    @discardableResult func create(_ name: String) throws -> Workstream {
        let stream = Workstream(name: name); streams.append(stream); try save(stream); return stream
    }
    func save(_ stream: Workstream) throws {
        try JSONEncoder().encode(stream).write(to: file(stream.id), options: .atomic)
        if let i = streams.firstIndex(where: { $0.id == stream.id }) { streams[i] = stream }
    }
    /// Changes one stream and saves it, whatever happened to the others since the caller last looked.
    func edit(_ id: String?, _ change: (inout Workstream) -> Void) throws {
        guard var stream = streams.first(where: { $0.id == id }) else { return }
        change(&stream); try save(stream)
    }
    func delete(_ id: String) throws {
        try FileManager.default.trashItem(at: file(id), resultingItemURL: nil); streams.removeAll { $0.id == id }
    }
    /// A meeting is in one work-stream at most. Its accepted cards stay where they are.
    func track(_ noteID: String, in target: String?) throws {
        for stream in streams where stream.meetings.contains(noteID) && stream.id != target {
            try edit(stream.id) { $0.meetings.removeAll { $0 == noteID }; $0.synced[noteID] = nil; $0.pending.removeAll { $0.source.noteID == noteID } }
        }
        try edit(target) { if !$0.meetings.contains(noteID) { $0.meetings.append(noteID) } }
    }
}

func workstreamSelfTest() throws {
    func check(_ condition: Bool, _ message: String) throws { if !condition { throw RecorderError.message(message) } }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-streams-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try WorkstreamStore(root: root)
    let id = try store.create("Blue Kite").id, other = try store.create("Other").id
    try store.track("n1", in: other); try store.track("n1", in: id)
    try check(store.stream(for: "n1")?.id == id && store.streams.filter { $0.meetings.contains("n1") }.count == 1, "a meeting sits in two streams")

    let day = Date(timeIntervalSinceNow: -5 * 86400)
    let first: [[String: Any]] = [["deliverable": "Send the pilot plan to Acme", "owner": "Nid", "evidence": "[00:15:00-00:18:00]"], ["deliverable": "Book the room for the next review with every partner"]]
    try store.edit(id) { stream in
        stream.propose(first, from: .init(noteID: "n1", date: day, evidence: ""), reply: ["items": [["action": 0, "title": "Pilot plan", "card": NSNull()]], "finished": []])
        for proposal in stream.pending { stream.accept(proposal.id) }
    }
    var stream = try WorkstreamStore(root: root).streams.first { $0.id == id }!   // read back from disk
    try check(stream.cards.map(\.title) == ["Pilot plan", "Book the room for the next review…"], "titles: \(stream.cards.map(\.title))")
    try check(stream.cards[0].sources[0].seconds == 900 && stream.cards[1].owner == nil && stream.pending.isEmpty, "source, owner or pending is wrong")

    // Minutes generated again: the same work, reworded, proposes nothing.
    let matched: [String: Any] = ["items": [["action": 0, "title": "x", "card": "c1"], ["action": 1, "title": "y", "card": "c2"]], "finished": []]
    stream.propose(first, from: .init(noteID: "n1", date: day, evidence: ""), reply: matched)
    try check(stream.pending.isEmpty, "regenerating proposed the same work again")

    // The next meeting rewords one card, finishes the other, and names a card that does not exist.
    let next = Card.Source(noteID: "n2", date: Date(timeIntervalSinceNow: 60), evidence: "")
    stream.propose([["deliverable": "ส่งแผน pilot ให้ Acme วันศุกร์", "target": "Friday"], ["deliverable": "Fix OCR"]], from: next,
                   reply: ["items": [["action": 0, "title": "แผน", "card": "c1"], ["action": 1, "title": "Fix OCR", "card": "c77"]], "finished": [["card": "c2", "reason": "room is booked"]]])
    try check(stream.pending.map(\.kind) == [.update, .new, .done], "kinds: \(stream.pending.map(\.kind))")
    for proposal in stream.pending { stream.accept(proposal.id) }
    try check(stream.cards.count == 3 && stream.cards[0].due == "Friday" && stream.cards[0].owner == "Nid" && stream.cards[0].sources.count == 2 && stream.cards[0].title == "Pilot plan", "the update did not land on its card")
    try check(stream.cards[1].column == .done && stream.cards[1].doneAt != nil, "the finished card is not done")

    // An older meeting tracked late adds evidence and changes nothing else.
    stream.propose([["deliverable": "Old wording", "owner": "Old", "target": "Monday"]], from: .init(noteID: "n0", date: .distantPast, evidence: ""), reply: ["items": [["action": 0, "title": "z", "card": "c1"]]])
    stream.accept(stream.pending[0].id)
    try check(stream.cards[0].owner == "Nid" && stream.cards[0].due == "Friday" && stream.cards[0].sources.count == 3, "an older meeting overwrote newer facts")

    stream.propose([["deliverable": "Anything"]], from: .init(noteID: "n3", date: Date(), evidence: ""), reply: nil)
    try check(stream.pending[0].unmatched && stream.pending[0].kind == .new, "a failed match is not marked")

    let before = stream.cards
    stream.merge("c3", into: "c1")
    try check(stream.cards.map(\.id) == ["c1", "c2"], "merge kept both cards")
    stream.unmerge("c1")
    try check(stream.cards.first { $0.id == "c3" } == before[2] && stream.cards[0].sources.count >= 2, "undoing a merge lost the card")

    var issue = LinkedIssue(url: "https://github.com/a/b/issues/1", title: "OCR", open: true, text: "body")
    stream.refresh("c3", issue); try check(stream.cards[2].column == .todo, "linking an open issue moved the card")
    issue.open = false; stream.refresh("c3", issue); try check(stream.cards[2].column == .done, "a closed issue left its card open")
    issue.open = true; stream.refresh("c3", issue); try check(stream.cards[2].column == .doing, "a reopened issue left its card done")
    try check(stream.context.contains("Issue https://github.com/a/b/issues/1 (open)"), "the issue is missing from the context")

    for (text, expected) in [("https://github.com/a/b/issues/12", "github.com a/b 12"), ("https://gitlab.corp.co/g/sub/p/-/issues/7", "gitlab.corp.co g/sub/p 7"),
                             ("a/b#3", "github.com a/b 3"), ("#9", "gitlab.com x/y 9"), ("https://github.com/a/b.git", "github.com a/b 0"), ("https://github.com/a/b/pull/4", "nil"), ("hello", "nil"), ("--method/x", "nil")] {
        let ref = IssueRef(text, repos: ["https://gitlab.com/x/y"])
        try check((ref.map { "\($0.host) \($0.project) \($0.number ?? 0)" } ?? "nil") == expected, "\(text) read as \(String(describing: ref))")
    }
    var words = Terms.adding("Blue Kite", heard: "blue guide", to: Terms.guide)
    words = Terms.adding("Blue Kite", heard: "บลูไคต์", to: Terms.adding("Blue Kite", heard: "blue guide", to: words)); words = Terms.adding("Acme", heard: "แอคมี", to: words)
    try check(words == Terms.guide + "Blue Kite = blue guide, บลูไคต์\nAcme = แอคมี\n", "the dictionary reads \(words)")
    try check(Terms.fix("ai at Thai AI, แอคมีส่ง", "ai", "A$1") == "A$1 at Thai AI, แอคมีส่ง" && Terms.fix("ทีมแอคมีส่ง", "แอคมี", "Acme") == "ทีมAcmeส่ง", "a correction changed the wrong words")
    print("PASS: dictionary lines merge, corrections replace whole words, streams persist, meetings propose and update cards without duplicates, older meetings do not overwrite, merges undo, issues move cards, issue links parse")
}
