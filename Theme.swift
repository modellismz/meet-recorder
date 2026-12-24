import Cocoa

// Every palette and font value comes from tokens.css.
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
        button.font = font("body", size: 12); button.bezelStyle = .rounded
        if primary { button.bezelColor = accent; button.contentTintColor = color("accent-ink") }
    }
    /// One line truncates; 0 lines wraps, at `preferredMaxLayoutWidth` when the caller sets it.
    static func label(_ text: String, size: CGFloat = 13, color: NSColor = Theme.ink, role: String = "body", lines: Int = 1) -> NSTextField {
        let label = lines == 1 ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
        label.font = font(role, size: size); label.textColor = color; label.maximumNumberOfLines = lines
        if lines == 1 { label.lineBreakMode = .byTruncatingTail }
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    /// A quiet symbol button. A nil target sends the action up the responder chain.
    static func icon(_ symbol: String, _ name: String, _ target: AnyObject?, _ action: Selector) -> NSButton {
        let button = NSButton(title: "", target: target, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name); button.imagePosition = .imageOnly
        button.toolTip = name; button.setAccessibilityLabel(name); quiet(button)
        return button
    }
    /// No bezel until the pointer is over it.
    static func quiet(_ button: NSButton) {
        button.font = font("body", size: 12); button.bezelStyle = .accessoryBar; button.showsBorderOnlyWhileMouseInside = true; button.contentTintColor = muted
    }
    /// A pull-down whose first menu item is the title the button shows.
    static func menu(_ label: String) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true); button.font = font("body", size: 12); button.setAccessibilityLabel(label)
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }
    static func stack(_ views: [NSView], vertical: Bool = false, spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views); stack.spacing = spacing; stack.distribution = .fill; stack.translatesAutoresizingMaskIntoConstraints = false
        if vertical { stack.orientation = .vertical; stack.alignment = .leading }
        return stack
    }
    static func scroll(_ document: NSView) -> NSScrollView {
        let scroll = NSScrollView(); scroll.documentView = document; scroll.drawsBackground = false
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        return scroll
    }
    /// Adds before it pins: a constraint between views with no common ancestor throws.
    static func pin(_ view: NSView, in parent: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        view.translatesAutoresizingMaskIntoConstraints = false; parent.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left), view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
            view.topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top), view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom)
        ])
    }
    /// A small sheet that asks for one line, or for a yes when `value` is nil. Cancel does nothing.
    static func prompt(_ title: String, _ info: String = "", value: String? = "", button: String, in window: NSWindow?, then: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = info
        alert.addButton(withTitle: button); alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        if let value { field.stringValue = value; field.font = font("body", size: 13); alert.accessoryView = field; alert.window.initialFirstResponder = field }
        alert.beginSheetModal(for: window) { response in
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn, value == nil || !text.isEmpty { then(text) }
        }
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
        formatter.dateFormat = "d MMM yyyy, HH:mm"; return formatter.string(from: date)
    }
}

/// A filled area, optionally rounded around one padded view.
final class SurfaceView: NSView {
    init(_ token: String, radius: CGFloat = 0, holding content: NSView? = nil, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        super.init(frame: .zero); wantsLayer = true
        layer?.backgroundColor = Theme.color(token).cgColor; layer?.cornerRadius = radius
        if let content { Theme.pin(content, in: self, insets: insets) }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The one filled button of a window. A native bezel loses its colour when another app is in front,
/// and that is where this window is during a call, so the button fills itself.
final class FilledButton: NSButton {
    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7) }
    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width, height: 28) }
    override func draw(_ dirtyRect: NSRect) {
        (bezelColor ?? Theme.accent).withAlphaComponent(!isEnabled ? 0.35 : isHighlighted ? 0.8 : 1).setFill(); shape.fill()
        let words = NSAttributedString(string: title, attributes: [.font: Theme.font("display", size: 12), .foregroundColor: isEnabled ? Theme.color("accent-ink") : Theme.ink]), size = words.size()
        words.draw(at: NSPoint(x: (bounds.width-size.width)/2, y: (bounds.height-size.height)/2))
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }
}

/// AppKit gives a progress bar no colour of its own, only the system accent.
final class ProgressLine: NSProgressIndicator {
    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 0, y: bounds.midY-2, width: bounds.width, height: 4), done = track.width * doubleValue / maxValue
        for (color, width) in [(Theme.color("rule"), track.width), (Theme.accent, done)] {
            color.setFill(); NSBezierPath(roundedRect: NSRect(x: 0, y: track.minY, width: width, height: 4), xRadius: 2, yRadius: 2).fill()
        }
    }
}

/// The window's one status line. It takes no room when there is nothing to say.
final class StatusLine: NSTextField {
    override var stringValue: String { didSet { isHidden = stringValue.isEmpty; toolTip = stringValue } }
}

final class QuietTabs: NSSegmentedControl {
    private var hovered = -1 { didSet { needsDisplay = true } }
    private var attributes: [NSAttributedString.Key: Any] { [.font: Theme.font("interface", size: 13)] }
    func fit() { for index in 0..<segmentCount { setWidth(ceil((label(forSegment: index)! as NSString).size(withAttributes: attributes).width) + 24, forSegment: index) } }
    override var intrinsicContentSize: NSSize { NSSize(width: (0..<segmentCount).reduce(0) { $0 + width(forSegment: $1) }, height: 32) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x; var edge: CGFloat = 0
        hovered = (0..<segmentCount).first { edge += width(forSegment: $0); return x < edge } ?? -1
    }
    override func mouseExited(with event: NSEvent) { hovered = -1 }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for index in 0..<segmentCount {
            let text = label(forSegment: index)! as NSString, size = text.size(withAttributes: attributes), selected = index == selectedSegment
            text.draw(at: NSPoint(x: x, y: (bounds.height-size.height)/2), withAttributes: attributes.merging([.foregroundColor: selected || hovered == index ? Theme.ink : Theme.muted]) { $1 })
            if selected { Theme.accent.setFill(); NSRect(x: x, y: isFlipped ? bounds.height-2 : 0, width: size.width, height: 2).fill() }
            if selected, window?.firstResponder === self {
                Theme.color("focus").setStroke(); let ring = NSBezierPath(roundedRect: NSRect(x: max(1, x-4), y: 4, width: size.width+4+min(3, x), height: bounds.height-10), xRadius: 4, yRadius: 4); ring.lineWidth = 2; ring.stroke()
            }
            x += width(forSegment: index)
        }
    }
}

final class MeetingRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.color("selection").setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    override var isEmphasized: Bool { get { true } set {} }
}
