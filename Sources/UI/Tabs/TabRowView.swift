import AppKit
import WindowPilotCore

// MARK: - SiteIcon

/// A site's icon, or its first letter on a color derived from its name, so a
/// site without a cached icon still looks the same every time.
enum SiteIcon {

    static let size: CGFloat = 20

    static func letter(for address: TabAddress) -> NSImage {
        let name = address.isWeb ? address.host : address.site
        let letter = String(name.first(where: { $0.isLetter || $0.isNumber }) ?? "•").uppercased()
        let hue = CGFloat(name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31 &+ $1.value) % 360 }) / 360
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor(hue: hue, saturation: 0.45, brightness: 0.62, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            let text = NSAttributedString(string: letter, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let bounds = text.size()
            text.draw(at: NSPoint(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2))
            return true
        }
    }
}

// MARK: - TabRowView

/// One page in the overview: icon, title, site. Click to go there; the close
/// button appears under the pointer.
final class TabRowView: NSView {

    enum Emphasis { case normal, faded, marked }

    let tab: BrowserTab
    var onClick: (() -> Void)?
    var onClose: (() -> Void)?

    var isSelected = false { didSet { refresh() } }
    var emphasis = Emphasis.normal { didSet { refresh() } }

    private let background = CALayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let siteLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var isHovered = false { didSet { refresh() } }
    private var isPressed = false

    init(tab: BrowserTab, icon: NSImage?) {
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        background.cornerRadius = 8
        background.cornerCurve = .continuous
        layer?.addSublayer(background)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        setIcon(icon)
        titleLabel.stringValue = tab.displayTitle
        titleLabel.font = .systemFont(ofSize: 13, weight: tab.isActive ? .semibold : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        siteLabel.stringValue = tab.address.site
        siteLabel.font = .systemFont(ofSize: 11)
        siteLabel.textColor = .secondaryLabelColor
        siteLabel.lineBreakMode = .byTruncatingMiddle

        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        closeButton.isHidden = true
        closeButton.toolTip = "Close tab"

        for view in [iconView, titleLabel, siteLabel, closeButton] { addSubview(view) }
        toolTip = "\(tab.displayTitle)\n\(tab.address.site)"
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setIcon(_ icon: NSImage?) { iconView.image = icon ?? SiteIcon.letter(for: tab.address) }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.frame = bounds.insetBy(dx: 6, dy: 1)
        CATransaction.commit()
        iconView.frame = NSRect(x: 16, y: (bounds.height - SiteIcon.size) / 2, width: SiteIcon.size, height: SiteIcon.size)
        let textX: CGFloat = 46
        let textWidth = bounds.width - textX - (isHovered ? 36 : 14)
        titleLabel.frame = NSRect(x: textX, y: 4, width: textWidth, height: 18)
        siteLabel.frame = NSRect(x: textX, y: 21, width: textWidth, height: 15)
        closeButton.frame = NSRect(x: bounds.width - 34, y: (bounds.height - 22) / 2, width: 22, height: 22)
    }

    private func refresh() {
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
        titleLabel.textColor = isSelected ? .white : .labelColor
        siteLabel.textColor = isSelected ? .white.withAlphaComponent(0.8) : .secondaryLabelColor
        closeButton.contentTintColor = isSelected ? .white : .secondaryLabelColor
        closeButton.isHidden = !isHovered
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

    @objc private func closeTab() { onClose?() }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "\(tab.displayTitle), \(tab.address.site)" }
    override func isAccessibilitySelected() -> Bool { isSelected }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Close tab") { [weak self] in
            self?.onClose?()
            return true
        }]
    }
}

// MARK: - TabGroupView

/// A frosted box holding one group.
final class TabGroupView: FrostedView {

    let group: TabGroup
    let rows: [TabRowView]
    var onPutAway: (() -> Void)?

    private let nameLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let putAwayButton = NSButton()

    init(group: TabGroup, rows: [TabRowView]) {
        self.group = group
        self.rows = rows
        super.init(radius: 14)

        nameLabel.stringValue = group.name
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        countLabel.stringValue = "\(group.tabs.count)"
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor

        putAwayButton.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "Put away \(group.name)")
        putAwayButton.isBordered = false
        putAwayButton.contentTintColor = .secondaryLabelColor
        putAwayButton.toolTip = "Put away: save these pages and close them"
        putAwayButton.target = self
        putAwayButton.action = #selector(putAway)
        // Incognito pages are never written down, so there is nothing to put away.
        putAwayButton.isHidden = group.tabs.allSatisfy(\.isPrivate)

        for view in [nameLabel, countLabel, putAwayButton] + rows as [NSView] { addSubview(view) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(group.name), \(group.tabs.count) tabs")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // A label drawn at exactly its intrinsic width still truncates.
        let nameWidth = min(ceil(nameLabel.intrinsicContentSize.width) + 6, bounds.width - 100)
        nameLabel.frame = NSRect(x: 16, y: 11, width: nameWidth, height: 18)
        countLabel.frame = NSRect(x: 16 + nameWidth + 2, y: 12, width: 40, height: 16)
        putAwayButton.frame = NSRect(x: bounds.width - 36, y: 8, width: 24, height: 24)
    }

    @objc private func putAway() { onPutAway?() }
}
