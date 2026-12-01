import Cocoa

struct FormattedDocument {
    let text: NSAttributedString
    var prefix: String = ""
}

enum DocumentFormatter {
    static var paragraph: NSMutableParagraphStyle {
        let value = NSMutableParagraphStyle(); value.minimumLineHeight = Theme.number("line-body"); value.lineSpacing = 4; value.paragraphSpacing = 12
        return value
    }
    static var base: [NSAttributedString.Key: Any] { [.font: Theme.font("body", size: Theme.number("text-body")), .foregroundColor: Theme.ink, .paragraphStyle: paragraph] }
    static func plain(_ text: String) -> FormattedDocument { FormattedDocument(text: NSAttributedString(string: text, attributes: base)) }
    static func transcript(_ source: String, translation: String) -> FormattedDocument {
        let result = NSMutableAttributedString(string: "")
        let regex = try! NSRegularExpression(pattern: "^\\[(\\d{2}:\\d{2}(?::\\d{2})?)(?:[–-]([0-9:]+))?\\]\\s*(.*)$")
        struct Passage {
            var time: String
            var body: String
            var tooltip: String
            var speaker: String?
            var start: Int
        }
        func elapsed(_ time: String) -> Int { time.split(separator: ":").reduce(0) { $0*60+(Int($1) ?? 0) } }
        func section(_ text: String, heading: String?) {
            if let heading { result.append(NSAttributedString(string: heading + "\n\n", attributes: [.font: Theme.font("display", size: 16), .foregroundColor: Theme.accent, .paragraphStyle: paragraph])) }
            var pendingTime: String?; var speaker: String?; var group: Passage?
            func emit(_ passage: Passage) {
                let style = paragraph; style.tabStops = [NSTextTab(textAlignment: .left, location: 72)]; style.defaultTabInterval = 72; style.headIndent = 72
                let body = passage.body
                let notice = body.hasPrefix("ข้อความถอดเสียงอัตโนมัติ")
                let block = NSMutableAttributedString(string: passage.time + "\t" + (passage.speaker.map { $0 + " · " } ?? "") + body + "\n", attributes: [.font: Theme.font(notice ? "interface" : "body", size: notice ? 11 : Theme.number("text-body")), .foregroundColor: notice ? Theme.muted : Theme.ink, .paragraphStyle: style])
                if !passage.time.isEmpty { block.addAttributes([.font: Theme.font("mono", size: 10), .foregroundColor: Theme.muted, .toolTip: passage.tooltip], range: NSRange(location: 0, length: (passage.time as NSString).length)) }
                if let role = passage.speaker { block.addAttributes([.font: Theme.font("display", size: 12), .foregroundColor: Theme.accent], range: NSRange(location: (passage.time as NSString).length+1, length: (role as NSString).length)) }
                result.append(block)
            }
            func flush() { if let passage = group { emit(passage) }; group = nil }
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                let ns = line as NSString
                var time = pendingTime ?? ""; var body = line; var tooltip = ""
                if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                    time = ns.substring(with: match.range(at: 1)); body = ns.substring(with: match.range(at: 3)); tooltip = ns.substring(with: match.range)
                    if time.hasPrefix("00:"), time.count == 8 { time = String(time.dropFirst(3)) }
                    if body == "System" || body == "You" { flush(); pendingTime = time; speaker = body; continue }
                }
                let passage = Passage(time: time, body: body, tooltip: tooltip, speaker: speaker, start: elapsed(time))
                // Group short timestamped fragments for reading; the raw transcript remains untouched.
                if var previous = group, speaker == nil, previous.speaker == nil, !time.isEmpty, !previous.time.isEmpty,
                   passage.start >= previous.start, passage.start-previous.start < 24, previous.body.count+body.count < 350 {
                    previous.body += " " + body; previous.tooltip += "\n" + tooltip; group = previous
                } else { flush(); group = passage }
                pendingTime = nil; speaker = nil
            }
            flush()
        }
        section(source, heading: nil)
        if !translation.isEmpty { section(translation, heading: "Translation") }
        if result.length == 0 { return plain("Your transcript will appear here.\n\nUse live translation while recording, or generate MoM after the meeting.") }
        return FormattedDocument(text: result)
    }
    static func minutes(_ source: String, title: String) -> FormattedDocument {
        var lines = source.components(separatedBy: .newlines); var prefix = ""
        if lines.first == title {
            prefix = lines.removeFirst() + "\n"
            while let first = lines.first, first.isEmpty || first == "Draft for review" || first.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil { prefix += lines.removeFirst() + "\n" }
        }
        let body = lines.joined(separator: "\n")
        let result = NSMutableAttributedString(string: body, attributes: base)
        let headings = Set(["Summary","Decisions","Action items","Recommendations","To confirm","สรุป","ข้อสรุป","งานติดตาม","ข้อเสนอเพิ่มเติม","ต้องยืนยัน"])
        var location = 0
        for line in lines {
            let range = NSRange(location: location, length: (line as NSString).length)
            if headings.contains(line) {
                let style = paragraph; style.paragraphSpacingBefore = location == 0 ? 0 : 20; style.paragraphSpacing = 8
                result.addAttributes([.font: Theme.font("display", size: 17), .foregroundColor: Theme.ink, .paragraphStyle: style], range: range)
            } else if line.hasPrefix("• ") {
                let style = paragraph; style.firstLineHeadIndent = 0; style.headIndent = 16; style.paragraphSpacing = 12
                result.addAttribute(.paragraphStyle, value: style, range: range)
                if let dash = line.range(of: " — ") {
                    let owner = NSRange(line.startIndex..<dash.lowerBound, in: line)
                    result.addAttributes([.font: Theme.font("display", size: 14), .foregroundColor: Theme.accent], range: NSRange(location: location+owner.location, length: owner.length))
                }
                if let target = line.range(of: "| Target:") {
                    let suffix = NSRange(target.lowerBound..<line.endIndex, in: line)
                    result.addAttributes([.font: Theme.font("interface", size: 12), .foregroundColor: Theme.muted], range: NSRange(location: location+suffix.location, length: suffix.length))
                }
            }
            location += (line as NSString).length + 1
        }
        return FormattedDocument(text: result, prefix: prefix)
    }
}

func formattingSelfTest() throws {
    guard Theme.number("text-body") == 15, Theme.tokens["color-paper"] != nil else { throw RecorderError.message("Design tokens missing") }
    let source = "Unicode meeting\n2026-11-11\nDraft for review\n\nSummary\n• สรุปภาษาไทย 🙂\n\nAction items\n• P.Bank — Review questionnaire | Target: Thursday\n"
    let formatted = DocumentFormatter.minutes(source, title: "Unicode meeting")
    guard formatted.prefix + formatted.text.string == source else { throw RecorderError.message("Minutes display changed source text") }
    let raw = "[00:14:03–00:14:08] ประโยคแรก 🙂\n[00:14:08–00:14:14] ประโยคที่สอง\n[00:14:31–00:14:39] Another paragraph"
    let transcript = DocumentFormatter.transcript(raw, translation: "")
    guard transcript.text.string.contains("ประโยคแรก 🙂 ประโยคที่สอง"), transcript.text.string.contains("14:31"), !transcript.text.string.contains("[00:") else { throw RecorderError.message("Transcript formatting failed") }
    print("PASS: bundled design tokens, Thai/emoji ranges, minutes round-trip, grouped transcript and time gutter")
}
