/// The label on the user's own screens. Never part of the picture that the call gets.
import AppKit
import QuartzCore

/// Main thread only.
final class Label {
    private static let margin = 16.0

    private let corner: Settings.Corner, monitor: String
    private var panels: [(panel: NSPanel, box: LabelBox, screen: NSScreen)] = []
    private var shown = (headline: "", lines: [String](), calm: false)
    private var hold: Status.Hold?, hint = "", ticking: Timer?

    init(corner: Settings.Corner, monitor: String) {
        (self.corner, self.monitor) = (corner, monitor)
        place()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.place() }
    }

    /// Hides itself when there is nothing to say. `calm` is for a muted mic: no need to be careful.
    func show(_ headline: String, _ lines: [String], calm: Bool, hold: Status.Hold? = nil, hint: String = "") {
        guard (headline, lines, calm) != shown || hold != self.hold else { return }
        let news = headline != shown.headline ? headline : lines.first { !shown.lines.contains($0) } ?? ""
        shown = (headline, lines, calm)
        (self.hold, self.hint) = (hold, hint)
        ticking?.invalidate()
        ticking = hold == nil ? nil : Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.tick() }
        if let ticking { RunLoop.main.add(ticking, forMode: .common) }
        tick()
        draw()
        announce(news)
    }

    /// Moves the bar on. It is full at the moment the gesture counts.
    private func tick() {
        guard let hold else { return }
        for (_, box, _) in panels { box.share = hold.share(at: CACurrentMediaTime()) }
    }

    /// One panel on every chosen screen.
    private func place() {
        for (panel, _, _) in panels { panel.orderOut(nil) }
        let named = NSScreen.screens.filter { $0.localizedName == monitor }
        panels = (named.isEmpty ? NSScreen.screens : named).map { screen in
            let box = LabelBox()
            return (Self.panel(box), box, screen)
        }
        draw()
    }

    private func draw() {
        for (panel, box, screen) in panels {
            guard !shown.headline.isEmpty || !shown.lines.isEmpty || hold != nil else {
                panel.orderOut(nil)
                continue
            }
            box.set(shown.headline, shown.lines, calm: shown.calm, hint: hold == nil ? "" : hint)
            let size = box.fittingSize
            panel.setFrame(CGRect(origin: Self.origin(of: size, in: screen.visibleFrame, corner), size: size), display: true)
            panel.orderFrontRegardless()
        }
    }

    /// Where a label of this size goes. Screens count from the bottom left.
    static func origin(of size: CGSize, in area: CGRect, _ corner: Settings.Corner) -> CGPoint {
        let left = corner == .topLeft || corner == .bottomLeft, top = corner == .topLeft || corner == .topRight
        return CGPoint(x: left ? area.minX + margin : area.maxX - margin - size.width,
                       y: top ? area.maxY - margin - size.height : area.minY + margin)
    }

    /// Never takes clicks or the keyboard, and stays above everything but an open menu, full-screen apps included.
    private static func panel(_ box: LabelBox) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.contentView = box
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false  // Slipring is hardly ever the active app
        panel.canHide = false
        panel.level = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none  // a shared screen should not give the trick away
        panel.animationBehavior = .none
        panel.setAccessibilityLabel("Slipring")
        return panel
    }

    /// VoiceOver cannot easily be moved to a panel that never takes the keyboard, so it is told what is new.
    private func announce(_ text: String) {
        guard !text.isEmpty, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}

/// What the label looks like, after the original.
final class LabelBox: NSView {
    private static let widest = 420.0
    private static let back = colour(0x141018, 0.88), edge = colour(0xFF8C80)
    private static let careful = colour(0xFFB3A8), calm = colour(0xCFCAD6), detail = colour(0xFFD479), action = colour(0x8CF5C0)

    private let headline = LabelBox.text(.systemFont(ofSize: 17, weight: .bold), careful)
    private let lines = LabelBox.text(.systemFont(ofSize: 13, weight: .medium), detail)
    private let hint = LabelBox.text(.systemFont(ofSize: 17, weight: .bold), action)
    private let bar = Bar(action)

    /// How full the bar is, from 0 to 1.
    var share = 0.0 { didSet { bar.share = share } }

    init() {
        super.init(frame: .zero)
        let stack = NSStackView(views: [hint, bar, headline, lines])
        stack.setCustomSpacing(8, after: hint)
        stack.setCustomSpacing(10, after: bar)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// With a hint, the bar is there too.
    func set(_ headline: String, _ lines: [String], calm: Bool, hint: String = "") {
        self.hint.stringValue = hint
        self.hint.isHidden = hint.isEmpty
        bar.isHidden = hint.isEmpty
        self.headline.stringValue = headline
        self.headline.textColor = calm ? Self.calm : Self.careful
        self.headline.isHidden = headline.isEmpty
        self.lines.stringValue = lines.joined(separator: "\n")
        self.lines.isHidden = lines.isEmpty
    }

    override func draw(_ dirty: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)  // 10 at the outer edge
        Self.back.setFill()
        box.fill()
        Self.edge.setStroke()
        box.lineWidth = 2
        box.stroke()
    }

    private static func text(_ font: NSFont, _ colour: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.font = font
        field.textColor = colour
        field.isSelectable = false
        field.preferredMaxLayoutWidth = widest
        return field
    }

    private static func colour(_ hex: Int, _ alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
    }
}

/// Fills up while the gesture is held.
private final class Bar: NSView {
    private let colour: NSColor
    var share = 0.0 { didSet { needsDisplay = true } }

    init(_ colour: NSColor) {
        self.colour = colour
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 240, height: 12) }

    override func draw(_ dirty: NSRect) {
        let round = bounds.height / 2, whole = NSBezierPath(roundedRect: bounds, xRadius: round, yRadius: round)
        colour.withAlphaComponent(0.25).setFill()
        whole.fill()
        whole.addClip()
        colour.setFill()
        CGRect(x: 0, y: 0, width: bounds.width * share, height: bounds.height).fill()
    }
}
