import AppKit

// MARK: - OverviewItemView

/// Something to pick in an overview. Handles pointer, selection and
/// accessibility; subclasses put the content in.
class OverviewItemView: NSView {

    enum Emphasis { case normal, faded, marked }

    let id: String
    var onClick: (() -> Void)?

    var isSelected = false { didSet { refresh() } }
    var emphasis = Emphasis.normal { didSet { refresh() } }
    private(set) var isHovered = false { didSet { refresh() } }

    private let background = CALayer()
    private var isPressed = false

    init(id: String, label: String, toolTip: String) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        background.cornerRadius = 8
        background.cornerCurve = .continuous
        layer?.addSublayer(background)
        self.toolTip = toolTip
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.frame = bounds.insetBy(dx: 6, dy: 1)
        CATransaction.commit()
    }

    func refresh() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor
            if isSelected {
                color = .controlAccentColor
            } else if emphasis == .marked {
                color = .controlAccentColor.withAlphaComponent(isHovered ? 0.45 : 0.3)
            } else if isHovered {
                color = .labelColor.withAlphaComponent(0.12)
            } else {
                color = .clear
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            background.backgroundColor = color.cgColor
            CATransaction.commit()
        }
        alphaValue = emphasis == .faded && !isHovered ? 0.22 : 1
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    // See WindowCardView: the first click in a non-activating panel must count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        defer { isPressed = false }
        if isPressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilitySelected() -> Bool { isSelected }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

// MARK: - OverviewRowView

/// One line of a box: icon, title, and a smaller second line that is left out
/// when empty.
class OverviewRowView: OverviewItemView {

    static let iconSize: CGFloat = 20

    let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    /// Room kept free at the right end.
    var trailingSpace: CGFloat { 14 }

    init(id: String, title: String, detail: String, isStrong: Bool = false) {
        super.init(
            id: id, label: detail.isEmpty ? title : "\(title), \(detail)",
            toolTip: detail.isEmpty ? title : "\(title)\n\(detail)"
        )
        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: isStrong ? .semibold : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.stringValue = detail
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.lineBreakMode = .byTruncatingMiddle
        for view in [iconView, titleLabel, detailLabel] { addSubview(view) }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let size = Self.iconSize
        iconView.frame = NSRect(x: 16, y: (bounds.height - size) / 2, width: size, height: size)
        let textX: CGFloat = 46
        let textWidth = bounds.width - textX - trailingSpace
        let titleY = detailLabel.stringValue.isEmpty ? (bounds.height - 18) / 2 : 4
        titleLabel.frame = NSRect(x: textX, y: titleY, width: textWidth, height: 18)
        detailLabel.frame = NSRect(x: textX, y: 21, width: textWidth, height: 15)
    }

    override func refresh() {
        super.refresh()
        titleLabel.textColor = isSelected ? .white : .labelColor
        detailLabel.textColor = isSelected ? .white.withAlphaComponent(0.8) : .secondaryLabelColor
    }
}

// MARK: - OverviewBoxView

/// A frosted box holding one group of rows, with an optional button for what
/// can be done with the group as a whole.
final class OverviewBoxView: FrostedView {

    struct Action {
        let symbol: String
        let name: String
        let toolTip: String
        let run: () -> Void
    }

    let rows: [OverviewRowView]

    private let nameLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let button = NSButton()
    private let action: Action?

    init(name: String, rows: [OverviewRowView], unit: String, action: Action?) {
        self.rows = rows
        self.action = action
        super.init(radius: 14)

        nameLabel.stringValue = name
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        countLabel.stringValue = "\(rows.count)"
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        for view in [nameLabel, countLabel] + rows as [NSView] { addSubview(view) }

        if let action {
            button.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: action.name)
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = action.toolTip
            button.target = self
            button.action = #selector(runAction)
            addSubview(button)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(name), \(rows.count) \(unit)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // A label drawn at exactly its intrinsic width still truncates.
        let nameWidth = min(ceil(nameLabel.intrinsicContentSize.width) + 6, bounds.width - 100)
        nameLabel.frame = NSRect(x: 16, y: 11, width: nameWidth, height: 18)
        countLabel.frame = NSRect(x: 16 + nameWidth + 2, y: 12, width: 40, height: 16)
        button.frame = NSRect(x: bounds.width - 36, y: 8, width: 24, height: 24)
    }

    @objc private func runAction() { action?.run() }
}
