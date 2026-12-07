import Cocoa

/// Asking one question about the open meeting: what may be sent, what counts as an answer, and what
/// a citation is allowed to claim.
///
/// The transcript on disk has no time anchors at all — transcript.txt is joined text, and only
/// transcript.json knows that a stretch of speech sits inside a 180 second transcription slice. So a
/// citation here names a window, never a second, and a claim whose quote cannot be found inside that
/// window is shown as unsupported rather than as an answer.

/// One exchange in the Ask conversation: what was asked, what came back, and whether each claim in
/// the answer could be found in the transcript.
struct AskTurn {
    var question: String
    var answer = ""
    var pending = false
    /// (quote, where it came from, one of: traced, wrong window, unsupported, no timestamps)
    var cites: [(quote: String, label: String, status: String)] = []
    var tally = ""
    var cost = ""
}

/// Draws the conversation as a conversation: the question in a bubble on the right, the answer in a
/// card on the left, and the evidence inside that card, each quote with its verdict as a chip.
///
/// This used to be one attributed string in the document editor. Its pieces were appended without
/// paragraph breaks, so the question, the answer and every quote ran into one paragraph that took
/// the question's right alignment, in the accent-ink colour meant for text on an accent fill: the
/// question was close to invisible and the answer read as one wall. Views give each part its own
/// box, so no part can inherit another's style.
enum AskChat {
    /// Offered on an empty thread. One click asks; these are the questions minutes are read for.
    static let suggestions = ["What was decided?", "Who has to do what, and by when?",
                              "What is still open?", "สรุปประเด็นสำคัญของการประชุมนี้"]
    /// Quotes shown before "Show all": the verdicts are the point, and seven raw ASR fragments in a
    /// row bury the answer they are meant to support.
    static let evidencePreview = 3

    /// The answer's lines. A model sometimes sends an escaped backslash-n instead of a newline, so both count.
    static func lines(_ answer: String) -> [String] {
        answer.replacingOccurrences(of: "\\n", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func statusTitle(_ status: String) -> String {
        switch status {
        case "traced": return "Traced"
        case "unsupported": return "Unsupported"
        case "wrong window": return "Wrong window"
        default: return "No timestamps"
        }
    }

    /// What Copy puts on the pasteboard for the Ask tab: the thread as plain text, verdicts included.
    static func plainText(_ turns: [AskTurn]) -> String {
        turns.map { turn -> String in
            var parts = ["Q: " + turn.question]
            if turn.pending { parts.append("A: (reading the transcript…)"); return parts.joined(separator: "\n") }
            parts.append("A: " + lines(turn.answer).joined(separator: "\n"))
            for cite in turn.cites {
                parts.append("  [\(statusTitle(cite.status))] “\(cite.quote)”" + (cite.label.isEmpty ? "" : " — " + cite.label))
            }
            if !turn.tally.isEmpty { parts.append(turn.tally + (turn.cost.isEmpty ? "" : " · " + turn.cost)) }
            return parts.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// The verdict on a claim is the one thing worth colouring: accent means the words are where the
    /// answer said they were, danger means the meeting never said them. A third colour for "cited one
    /// slice off" would read as a verdict of its own when the words really were said, just elsewhere.
    static func tint(_ status: String) -> NSColor {
        switch status {
        case "traced": return Theme.color("accent").withAlphaComponent(0.18)
        case "unsupported": return Theme.color("danger").withAlphaComponent(0.20)
        default: return Theme.color("rule")
        }
    }
    static func chipInk(_ status: String) -> NSColor {
        switch status {
        case "traced": return Theme.color("accent")
        case "unsupported": return Theme.color("danger")
        default: return Theme.muted
        }
    }

    // Every label gets an explicit, measured width: a wrapping label left to auto layout inside a
    // stack view guesses its height from a width it has not been given yet.

    static func label(_ text: String, _ font: NSFont, _ color: NSColor, maxWidth: CGFloat, wraps: Bool = true) -> NSTextField {
        let field = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        field.font = font; field.textColor = color; field.isSelectable = wraps
        field.translatesAutoresizingMaskIntoConstraints = false
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 6
        let width = max(1, min(natural, maxWidth))
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        return field
    }

    static func box(_ content: NSView, fill: NSColor, stroke: NSColor? = nil, radius: CGFloat = 12,
                    padding: NSEdgeInsets) -> NSView {
        let container = NSView(); container.wantsLayer = true
        container.layer?.backgroundColor = fill.cgColor; container.layer?.cornerRadius = radius
        if let stroke { container.layer?.borderColor = stroke.cgColor; container.layer?.borderWidth = 1 }
        container.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: padding.left),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -padding.right),
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: padding.top),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -padding.bottom)
        ])
        return container
    }

    static func spacer() -> NSView {
        let view = NSView(); view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }

    static func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .horizontal; stack.alignment = .top; stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    static func chip(_ status: String) -> NSView {
        let text = label(statusTitle(status).uppercased(), Theme.font("interface", size: 9.5), chipInk(status), maxWidth: 200, wraps: false)
        return box(text, fill: tint(status), radius: 4, padding: NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6))
    }

    /// The person's question: a right-hand bubble sized to the question, never wider than most of the row.
    static func question(_ text: String, width: CGFloat) -> NSView {
        let words = label(text, Theme.font("body", size: 14), Theme.ink, maxWidth: min(width * 0.7, 560) - 28)
        let bubble = box(words, fill: Theme.color("accent").withAlphaComponent(0.16),
                         padding: NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14))
        return row([spacer(), bubble])
    }

    static func pending(width: CGFloat) -> NSView {
        let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .small
        spinner.translatesAutoresizingMaskIntoConstraints = false; spinner.startAnimation(nil)
        let text = label("Reading this meeting's transcript…", Theme.font("interface", size: 13), Theme.muted, maxWidth: width, wraps: false)
        let line = NSStackView(views: [spinner, text]); line.spacing = 8
        let card = box(line, fill: Theme.color("panel"), stroke: Theme.color("rule"),
                       padding: NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))
        return row([card, spacer()])
    }

    /// The answer card: the reply first and largest, then the evidence with a verdict on each quote,
    /// then what it cost. Only the first few quotes show until the person asks for all of them.
    static func answer(_ turn: AskTurn, index: Int, expanded: Bool, width: CGFloat,
                       target: AnyObject, toggle: Selector) -> NSView {
        let inner = min(width * 0.88, 760) - 36
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        for (position, line) in lines(turn.answer).enumerated() {
            if let bullet = ["· ", "- ", "• ", "* "].first(where: line.hasPrefix) {
                let mark = label("•", Theme.font("body", size: 14), Theme.muted, maxWidth: 12, wraps: false)
                let words = label(String(line.dropFirst(bullet.count)), Theme.font("body", size: 14), Theme.ink, maxWidth: inner - 18)
                let item = NSStackView(views: [mark, words]); item.alignment = .top; item.spacing = 6
                stack.addArrangedSubview(item)
            } else {
                stack.addArrangedSubview(label(line, Theme.font("body", size: position == 0 ? 15 : 14), Theme.ink, maxWidth: inner))
            }
        }
        if !turn.cites.isEmpty {
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: last) }
            let rule = NSBox(); rule.boxType = .separator; rule.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(rule)
            rule.widthAnchor.constraint(equalToConstant: inner).isActive = true
            stack.setCustomSpacing(10, after: rule)
            let heading = "EVIDENCE" + (turn.tally.isEmpty ? "" : "  ·  " + turn.tally)
            let title = label(heading, Theme.font("interface", size: 10.5), Theme.muted, maxWidth: inner)
            stack.addArrangedSubview(title)
            stack.setCustomSpacing(10, after: title)
            let shown = expanded ? turn.cites : Array(turn.cites.prefix(evidencePreview))
            for cite in shown {
                var top: [NSView] = [chip(cite.status)]
                if !cite.label.isEmpty { top.append(label(cite.label, Theme.font("interface", size: 10.5), Theme.muted, maxWidth: inner - 120)) }
                let header = NSStackView(views: top); header.spacing = 8; header.alignment = .centerY
                let quote = label("“" + cite.quote + "”", Theme.font("body", size: 12.5), Theme.muted, maxWidth: inner)
                let item = NSStackView(views: [header, quote]); item.orientation = .vertical; item.alignment = .leading; item.spacing = 4
                stack.addArrangedSubview(item)
                stack.setCustomSpacing(12, after: item)
            }
            if turn.cites.count > evidencePreview {
                let more = NSButton(title: expanded ? "Show fewer" : "Show all \(turn.cites.count) quotes", target: target, action: toggle)
                more.isBordered = false
                more.attributedTitle = NSAttributedString(string: more.title + (expanded ? "" : "  ›"), attributes: [
                    .font: Theme.font("interface", size: 11.5), .foregroundColor: Theme.color("accent")])
                more.tag = index
                stack.addArrangedSubview(more)
            }
        }
        if !turn.cost.isEmpty {
            stack.addArrangedSubview(label(turn.cost, Theme.font("interface", size: 10.5), Theme.muted.withAlphaComponent(0.75), maxWidth: inner, wraps: false))
        }
        let card = box(stack, fill: Theme.color("panel"), stroke: Theme.color("rule"),
                       padding: NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18))
        return row([card, spacer()])
    }

    /// An empty thread says what the tab does and offers questions that work on any meeting.
    static func empty(_ invitation: String, available: Bool, width: CGFloat, target: AnyObject, ask: Selector) -> NSView {
        let column = min(width - 40, 520)
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let title = label("Ask this meeting", Theme.font("display", size: 18), Theme.ink, maxWidth: column, wraps: false)
        let text = label(invitation, Theme.font("interface", size: 13), Theme.muted, maxWidth: column)
        stack.addArrangedSubview(title); stack.addArrangedSubview(text)
        if available {
            stack.setCustomSpacing(18, after: text)
            for suggestion in suggestions {
                let button = NSButton(title: suggestion, target: target, action: ask)
                Theme.button(button); button.font = Theme.font("body", size: 13)
                stack.addArrangedSubview(button)
            }
        }
        let centred = row([spacer(), stack, spacer()]); centred.distribution = .equalCentering
        return centred
    }
}

enum MeetingQnA {
    /// The same ceiling the minutes prompt refuses to read past. Asking has to be answered from the
    /// whole meeting or refused out loud; trimming the transcript silently would answer from part of
    /// a meeting while claiming to have read it.
    static let characterCap = 450_000

    static func size(_ parts: [String]) -> Int { parts.reduce(0) { $0 + $1.count } }
    static func overCap(_ parts: [String]) -> Bool { size(parts) > characterCap }

    struct Segment: Equatable {
        let index: Int
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }

    struct Quote: Equatable {
        let quote: String
        let segment: Int
        let window: [Double]?
    }

    /// Lower case, single spaces, one spelling for a thousands separator — the same rules the score
    /// harness uses, so the two never disagree about what is grounded.
    static func normalized(_ text: String) -> String {
        let folded = text.lowercased().replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let parts = folded.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return collapsingSeparators(parts.joined(separator: " "))
    }

    /// "18,000", "18 000" and "18000" are one number, and treating them as three grades a correct
    /// answer wrong.
    private static func collapsingSeparators(_ text: String) -> String {
        let characters = Array(text)
        var output = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "," || character == " ", index > 0, index + 1 < characters.count,
               characters[index - 1].isNumber, characters[index + 1].isNumber {
                var following = index + 1
                while following < characters.count, characters[following].isNumber { following += 1 }
                let group = following - index - 1
                if group == 3 || group == 6 || group == 9 {   // a thousands group, so one number
                    index += 1
                    continue
                }
            }
            output.append(character)
            index += 1
        }
        return output
    }

    /// Speech with the transcription noise taken out. A Thai ASR slice puts spaces in the middle of
    /// words and repeats them differently on every pass, so comparing exact characters would call
    /// real speech unsupported. Whitespace and punctuation carry nothing in what was said.
    static func speech(_ text: String) -> String {
        // Letters, digits, and the whole Thai block. Foundation's `alphanumerics` is `IsAlphabetic`,
        // which admits combining marks in some scripts and not in others, so leaning on it made this
        // rule and the harness's Python rule disagree on Thai — the one language this product exists
        // for. Naming the alphabet keeps both sides honest; tests/test_ask_eval.py runs them over the
        // same strings and fails if they ever part again.
        normalized(text).unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
                || (0x0E00...0x0E7F).contains($0.value)
        }.map { String($0) }.joined()
    }

    static func segments(from transcriptJSON: Data?) -> [Segment] {
        guard let data = transcriptJSON,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["segments"] as? [[String: Any]] else { return [] }
        return raw.enumerated().compactMap { index, item in
            let text = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Segment(index: index, start: (item["start"] as? Double) ?? 0,
                           end: (item["end"] as? Double) ?? 0, text: text)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded()), hours = whole / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, whole % 3600 / 60, whole % 60)
                         : String(format: "%02d:%02d", whole % 3600 / 60, whole % 60)
    }

    /// Where a claim came from, in the units the store can actually support.
    static func citationLabel(_ quote: Quote, anchors: String) -> String {
        // Only the segment json can support a window. A zero-length window is the pipeline saying it
        // has no anchors at all, not a meeting that began and ended at midnight.
        guard anchors == "json", let window = quote.window, window.count == 2, window[1] > window[0] else {
            return anchors == "json" ? "segment \(quote.segment) · the cited segment is not in this transcript"
                                     : "no timestamps available for this transcript"
        }
        let width = Media.length(window[1] - window[0])
        return "window \(clock(window[0]))–\(clock(window[1]))" + (width.isEmpty ? "" : " · about \(width) of speech")
    }

    /// A quote with no words in it proves nothing. `"some text".contains("")` is true, so an empty
    /// fold would otherwise make "!!!" acceptable verbatim evidence.
    static func groundedInTranscript(_ quote: Quote, _ transcript: String) -> Bool {
        let wanted = speech(quote.quote)
        return !wanted.isEmpty && speech(transcript).contains(wanted)
    }

    /// The claim stands only if its words are inside the window it cites.
    static func grounded(_ quote: Quote, in segments: [Segment]) -> Bool {
        guard let segment = segments.first(where: { $0.index == quote.segment }) else { return false }
        return groundedInTranscript(quote, segment.text)
    }

    /// Where those words were actually said, which is not always where the endpoint said they were.
    static func locate(_ quote: Quote, in segments: [Segment]) -> Segment? {
        let wanted = speech(quote.quote)
        guard !wanted.isEmpty else { return nil }
        return segments.first { speech($0.text).contains(wanted) }
    }

    static func windowLabel(_ segment: Segment) -> String {
        "window \(clock(segment.start))–\(clock(segment.end))"
    }

    static func quotes(_ payload: [[String: Any]]) -> [Quote] {
        payload.compactMap { item in
            guard let quote = item["quote"] as? String else { return nil }
            let window = (item["window"] as? [Any])?.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            return Quote(quote: quote, segment: (item["segment"] as? Int) ?? -1, window: window)
        }
    }
}

/// Headless check of the asking rules. The tab itself cannot be clicked from a test on this machine,
/// so everything the tab decides is checked here instead.
func askSelfTest() throws {
    let fixture = #"{"segments":[{"start":0,"end":180,"text":"The cut-off is Thursday at 3 pm."},{"start":180,"end":360,"text":"The CDN bill is 18,000 baht a month."},{"start":360,"end":540,"text":""}]}"#
    let segments = MeetingQnA.segments(from: fixture.data(using: .utf8))
    guard segments.count == 2 else { throw RecorderError.message("an empty segment was offered as evidence") }
    guard segments[1].start == 180, segments[1].end == 360 else { throw RecorderError.message("segment anchors were lost") }

    let inside = MeetingQnA.Quote(quote: "The CDN bill is 18,000 baht a month.", segment: 1, window: [180, 360])
    let paraphrase = MeetingQnA.Quote(quote: "the bill was eighteen thousand", segment: 1, window: [180, 360])
    let wrongWindow = MeetingQnA.Quote(quote: "The cut-off is Thursday at 3 pm.", segment: 1, window: [180, 360])
    guard MeetingQnA.grounded(inside, in: segments) else { throw RecorderError.message("a real quote was called unsupported") }
    guard !MeetingQnA.grounded(paraphrase, in: segments) else { throw RecorderError.message("a paraphrase passed as a quote") }
    guard !MeetingQnA.grounded(wrongWindow, in: segments) else { throw RecorderError.message("a quote cited to the wrong segment passed") }

    // The same speech as the transcriber wrote it, and as the model quoted it: same letters, the
    // spacing in the middle of words differs, which is normal for Thai ASR.
    let thai = MeetingQnA.Quote(quote: "ใช่ แบ่ง แบ่ง เป็นสองอันซึ่่งซึ่่งมัน มันเดินขนาน", segment: 1, window: [180, 360])
    let thaiTranscript = [MeetingQnA.Segment(index: 1, start: 180, end: 360,
                                             text: "ใช่ แบ่ง แบ่ง เป็นสองอันซึ่่ง ซึ่่งมัน มันเดินขนานกันไปได้ ครับ")]
    guard MeetingQnA.grounded(thai, in: thaiTranscript) else { throw RecorderError.message("ASR spacing noise made real speech unsupported") }

    let misfiled = MeetingQnA.Quote(quote: "The cut-off is Thursday at 3 pm.", segment: 1, window: [180, 360])
    guard !MeetingQnA.grounded(misfiled, in: segments), MeetingQnA.locate(misfiled, in: segments)?.index == 0,
          MeetingQnA.windowLabel(MeetingQnA.Segment(index: 1, start: 180, end: 360, text: "")) == "window 03:00–06:00"
    else { throw RecorderError.message("a quote cited to the wrong window was not located where it was said") }
    guard MeetingQnA.locate(MeetingQnA.Quote(quote: "nothing like this was said", segment: 1, window: nil), in: segments) == nil
    else { throw RecorderError.message("words that are not in the meeting were located anyway") }

    let punctuation = MeetingQnA.Quote(quote: "!!!", segment: 1, window: [180, 360])
    guard !MeetingQnA.grounded(punctuation, in: segments), MeetingQnA.locate(punctuation, in: segments) == nil,
          !MeetingQnA.groundedInTranscript(punctuation, "anything at all")
    else { throw RecorderError.message("a quote with no words in it was accepted as evidence") }
    let unanchored = MeetingQnA.Quote(quote: "The cut-off is Thursday at 3 pm.", segment: 0, window: [0, 0])
    guard MeetingQnA.citationLabel(unanchored, anchors: "text").contains("no timestamps available")
    else { throw RecorderError.message("a transcript with no anchors was labelled as a window") }
    guard MeetingQnA.groundedInTranscript(MeetingQnA.Quote(quote: "18 000 baht", segment: 0, window: nil),
                                          "The CDN bill is 18,000 baht a month.")
    else { throw RecorderError.message("an inline transcript could not be checked for a quote") }

    let spelled = MeetingQnA.Quote(quote: "18 000 baht", segment: 1, window: [180, 360])
    guard MeetingQnA.grounded(spelled, in: segments) else { throw RecorderError.message("a number written another way failed") }
    let offByOne = MeetingQnA.Quote(quote: "17,500 baht", segment: 1, window: [180, 360])
    guard !MeetingQnA.grounded(offByOne, in: segments) else { throw RecorderError.message("a one-step-off number passed as a quote") }

    let label = MeetingQnA.citationLabel(inside, anchors: "json")
    guard label.contains("03:00–06:00") else { throw RecorderError.message("citation window wording: " + label) }
    guard MeetingQnA.citationLabel(MeetingQnA.Quote(quote: "x", segment: 0, window: nil), anchors: "text")
        .contains("no timestamps available") else { throw RecorderError.message("an unanchored transcript claimed seconds") }
    guard MeetingQnA.clock(3723) == "1:02:03", MeetingQnA.clock(95) == "01:35" else { throw RecorderError.message("clock formatting") }

    let short = MeetingQnA.overCap([String(repeating: "a", count: 1000)])
    let long = MeetingQnA.overCap([String(repeating: "a", count: MeetingQnA.characterCap), "question"])
    guard !short, long else { throw RecorderError.message("the character cap does not bite") }
    print("PASS: anchors read from the segment json, unsupported claims detected, citations labelled as windows, over-cap meetings refused")
}
