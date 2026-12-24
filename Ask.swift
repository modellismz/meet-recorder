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

/// Draws the conversation: the question in a bubble on the right, the answer as plain text on the
/// page, and its evidence folded behind the one line that says how much of it held up.
enum AskChat {
    /// Offered on an empty thread. One click asks; these are the questions minutes are read for.
    static let suggestions = ["What was decided?", "Who has to do what, and by when?",
                              "What is still open?", "สรุปประเด็นสำคัญของการประชุมนี้"]

    /// The answer's lines. A model sometimes sends an escaped backslash-n instead of a newline, so both count.
    static func lines(_ answer: String) -> [String] {
        answer.replacingOccurrences(of: "\\n", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func verdict(_ cite: (quote: String, label: String, status: String)) -> String {
        let words = ["traced": "Traced", "unsupported": "Not in the transcript", "wrong window": "Said at another time"][cite.status] ?? "In the transcript, which has no timestamps"
        return words + (cite.label.isEmpty ? "" : ", " + cite.label)
    }

    /// What Copy puts on the pasteboard for the Ask tab: the thread as plain text, verdicts included.
    static func plainText(_ turns: [AskTurn]) -> String {
        turns.map { turn in
            let answer = turn.pending ? ["A: (reading the transcript…)"]
                : ["A: " + lines(turn.answer).joined(separator: "\n")] + turn.cites.map { "  “\($0.quote)” (\(verdict($0)))" } + [turn.tally, turn.cost].filter { !$0.isEmpty }
            return (["Q: " + turn.question] + answer).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    static func text(_ text: String, size: CGFloat = 14, color: NSColor = Theme.ink, width: CGFloat) -> NSTextField {
        let label = Theme.label(text, size: size, color: color, lines: 0); label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return label
    }

    static func question(_ words: String, width: CGFloat) -> NSView {
        Theme.stack([NSView(), SurfaceView("selection", radius: 12, holding: text(words, width: min(width * 0.7, 520)), insets: NSEdgeInsets(top: 7, left: 14, bottom: 7, right: 14))])
    }

    static func pending() -> NSView {
        let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .small; spinner.startAnimation(nil)
        return Theme.stack([spinner, Theme.label("Reading the transcript…", color: Theme.muted), NSView()])
    }

    static func answer(_ turn: AskTurn, index: Int, expanded: Bool, width: CGFloat, target: AnyObject, toggle: Selector) -> NSView {
        let width = min(width, 680)
        let stack = Theme.stack(lines(turn.answer).map { line in
            guard let bullet = ["· ", "- ", "• ", "* "].first(where: line.hasPrefix) else { return text(line, width: width) }
            let item = Theme.stack([Theme.label("•", size: 14, color: Theme.muted), text(String(line.dropFirst(bullet.count)), width: width - 16)]); item.alignment = .firstBaseline
            return item
        }, vertical: true, spacing: 6)
        guard !turn.tally.isEmpty else { return stack }
        let evidence = Theme.icon(expanded ? "chevron.down" : "chevron.right", expanded ? "Hide the quotes" : "Show the quotes", target, toggle)
        evidence.title = turn.tally; evidence.imagePosition = .imageLeading; evidence.isBordered = false; evidence.tag = index; evidence.isEnabled = !turn.cites.isEmpty
        stack.addArrangedSubview(evidence)
        guard expanded else { return stack }
        for cite in turn.cites {
            stack.addArrangedSubview(Theme.stack([text("“" + cite.quote + "”", size: 13, width: width),
                                                  text(verdict(cite), size: 12, color: cite.status == "unsupported" ? Theme.color("danger") : Theme.muted, width: width)], vertical: true, spacing: 1))
        }
        if !turn.cost.isEmpty { stack.addArrangedSubview(text(turn.cost, size: 12, color: Theme.muted, width: width)) }
        return stack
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
            return anchors == "json" ? "segment \(quote.segment), the cited segment is not in this transcript"
                                     : "no timestamps available for this transcript"
        }
        let width = Media.length(window[1] - window[0])
        return "window \(clock(window[0]))–\(clock(window[1]))" + (width.isEmpty ? "" : ", about \(width) of speech")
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
