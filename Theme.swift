import Cocoa

// Hallmark · native Workbench · Graphite · modern-minimal · all palette/font values consume tokens.css.
enum Theme {
    static let tokens: [String: String] = {
        guard let url = Bundle.main.url(forResource: "tokens", withExtension: "css"), let source = try? String(contentsOf: url, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: "--([a-z0-9-]+):\\s*([^;]+);") else { return [:] }
        let text = source as NSString
        return Dictionary(uniqueKeysWithValues: regex.matches(in: source, range: NSRange(location: 0, length: text.length)).map { (text.substring(with: $0.range(at: 1)), text.substring(with: $0.range(at: 2))) })
    }()
    static func number(_ key: String) -> CGFloat { CGFloat(Double((tokens[key] ?? "0").replacingOccurrences(of: "px", with: "")) ?? 0) }
    static func font(_ role: String, size: CGFloat) -> NSFont {
        let name = (tokens["font-" + role] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size)
    }
    static func color(_ name: String) -> NSColor {
        guard let value = tokens["color-" + name] else { return .labelColor }
        let parts = value.replacingOccurrences(of: "oklch(", with: "").replacingOccurrences(of: ")", with: "").split(separator: " ")
        guard parts.count == 3, let lightness = Double(parts[0].replacingOccurrences(of: "%", with: "")), let chroma = Double(parts[1]), let hue = Double(parts[2]) else { return .labelColor }
        let l = lightness / 100, a = chroma * cos(hue * .pi / 180), b = chroma * sin(hue * .pi / 180)
        let ll = pow(l + 0.3963377774*a + 0.2158037573*b, 3)
        let mm = pow(l - 0.1055613458*a - 0.0638541728*b, 3)
        let ss = pow(l - 0.0894841775*a - 1.2914855480*b, 3)
        func srgb(_ v: Double) -> CGFloat { CGFloat(max(0, min(1, v <= 0.0031308 ? 12.92*v : 1.055*pow(v, 1/2.4)-0.055))) }
        return NSColor(srgbRed: srgb(4.0767416621*ll-3.3077115913*mm+0.2309699292*ss), green: srgb(-1.2684380046*ll+2.6097574011*mm-0.3413193965*ss), blue: srgb(-0.0041960863*ll-0.7034186147*mm+1.7076147010*ss), alpha: 1)
    }
    static var paper: NSColor { color("paper") }
    static var ink: NSColor { color("ink") }
    static var muted: NSColor { color("muted") }
    static var accent: NSColor { color("accent") }
    static func button(_ button: NSButton, primary: Bool = false) {
        button.font = font("interface", size: 12)
        button.bezelStyle = .rounded; button.controlSize = .regular
        button.contentTintColor = primary ? color("accent-ink") : ink
        if primary { button.bezelColor = accent }
    }
    static func date(_ note: MeetingNote) -> String {
        var date = note.created
        if let audio = note.audio, let regex = try? NSRegularExpression(pattern: "Meeting-(\\d{4}-\\d{2}-\\d{2})T(\\d{2})-(\\d{2})-(\\d{2})Z"),
           let match = regex.firstMatch(in: audio, range: NSRange(audio.startIndex..., in: audio)) {
            let source = audio as NSString
            let iso = "\(source.substring(with: match.range(at: 1)))T\(source.substring(with: match.range(at: 2))):\(source.substring(with: match.range(at: 3))):\(source.substring(with: match.range(at: 4)))Z"
            date = ISO8601DateFormatter().date(from: iso) ?? date
        }
        let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy · HH:mm"; return formatter.string(from: date)
    }
}

final class SurfaceView: NSView {
    let token: String
    init(_ token: String) { self.token = token; super.init(frame: .zero); wantsLayer = true; layer?.backgroundColor = Theme.color(token).cgColor }
    required init?(coder: NSCoder) { fatalError() }
}

final class QuietTabs: NSSegmentedControl {
    var hoveredSegment = -1
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseMoved(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x; var edge: CGFloat = 0; hoveredSegment = -1
        for index in 0..<segmentCount { edge += width(forSegment: index); if x < edge { hoveredSegment = index; break } }
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { hoveredSegment = -1; needsDisplay = true }
    override func becomeFirstResponder() -> Bool { let value = super.becomeFirstResponder(); needsDisplay = true; return value }
    override func resignFirstResponder() -> Bool { let value = super.resignFirstResponder(); needsDisplay = true; return value }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for index in 0..<segmentCount {
            let width = self.width(forSegment: index)
            let selected = index == selectedSegment
            let text = (label(forSegment: index) ?? "") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(selected ? "display" : "interface", size: 13), .foregroundColor: (selected || hoveredSegment == index) ? Theme.ink : Theme.muted]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: x + (width-size.width)/2, y: (bounds.height-size.height)/2), withAttributes: attributes)
            if selected { Theme.accent.setFill(); NSBezierPath(roundedRect: NSRect(x: x+12, y: isFlipped ? bounds.height-2 : 1, width: width-24, height: 2), xRadius: 1, yRadius: 1).fill() }
            x += width
        }
        if window?.firstResponder === self {
            Theme.color("focus").setStroke(); let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4); ring.lineWidth = 2; ring.stroke()
        }
    }
}

final class MeetingRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        Theme.color("selection").setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 6, yRadius: 6).fill()
        Theme.accent.setFill(); NSRect(x: 4, y: 12, width: 2, height: bounds.height-24).fill()
    }
    override var isEmphasized: Bool { get { true } set {} }
}
