import AppKit
import WindowPilotCore

// MARK: - SiteIcon

/// A site's icon, or its first letter on a color derived from its name, so a
/// site without a cached icon still looks the same every time.
enum SiteIcon {

    private static let size = OverviewRowView.iconSize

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

/// One page in the overview. The close button appears under the pointer.
final class TabRowView: OverviewRowView {

    let tab: BrowserTab
    var onClose: (() -> Void)?

    private let closeButton = NSButton()

    override var trailingSpace: CGFloat { isHovered ? 36 : 14 }

    init(tab: BrowserTab, icon: NSImage?) {
        self.tab = tab
        super.init(id: tab.id, title: tab.displayTitle, detail: tab.address.site, isStrong: tab.isActive)
        setIcon(icon)

        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        closeButton.toolTip = "Close tab"
        addSubview(closeButton)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setIcon(_ icon: NSImage?) { iconView.image = icon ?? SiteIcon.letter(for: tab.address) }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: bounds.width - 34, y: (bounds.height - 22) / 2, width: 22, height: 22)
    }

    override func refresh() {
        super.refresh()
        closeButton.contentTintColor = isSelected ? .white : .secondaryLabelColor
        closeButton.isHidden = !isHovered
    }

    @objc private func closeTab() { onClose?() }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Close tab") { [weak self] in
            self?.onClose?()
            return true
        }]
    }
}
