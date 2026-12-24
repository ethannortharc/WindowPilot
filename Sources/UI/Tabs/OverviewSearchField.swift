import AppKit

// MARK: - OverviewSearchField

/// The overview's one text field. It keeps keyboard focus the whole time, so
/// movement keys are handed to the panel instead of moving a cursor.
final class OverviewSearchField: NSTextField, NSTextFieldDelegate {

    enum Key { case up, down, left, right, enter, escape }

    var onChange: ((String) -> Void)?
    /// Returns false to let the field handle the key itself.
    var onKey: ((Key) -> Bool)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 18)
        usesSingleLineMode = true
        cell?.isScrollable = true
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ notification: Notification) { onChange?(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)): return onKey?(.escape) ?? false
        case #selector(insertNewline(_:)): return onKey?(.enter) ?? false
        case #selector(moveUp(_:)): return onKey?(.up) ?? false
        case #selector(moveDown(_:)): return onKey?(.down) ?? false
        // Left and right belong to the text while there is some.
        case #selector(moveLeft(_:)): return stringValue.isEmpty && onKey?(.left) ?? false
        case #selector(moveRight(_:)): return stringValue.isEmpty && onKey?(.right) ?? false
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)): return true
        default: return false
        }
    }
}

// MARK: - FrostedView

/// Frosted glass with a tint of its own. The system material alone takes on the
/// brightness of whatever is behind it; over a white window in dark mode that
/// leaves white text on light gray. The tint keeps text readable over any desktop.
class FrostedView: NSVisualEffectView {

    private let tint = TintView()
    private let radius: CGFloat?

    /// - Parameter radius: nil for fully rounded ends.
    init(radius: CGFloat? = nil) {
        self.radius = radius
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        tint.autoresizingMask = [.width, .height]
        addSubview(tint)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        applyRoundedCorners(radius: radius ?? floor(bounds.height / 2))
    }

    // Clicks between the controls stay here instead of dismissing the overview.
    override func mouseDown(with event: NSEvent) {}

    private final class TintView: NSView {
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.backgroundColor = isDark
                ? NSColor(white: 0.08, alpha: 0.62).cgColor
                : NSColor(white: 1, alpha: 0.55).cgColor
        }
    }
}

// MARK: - ActionButton

/// Text button driven by a closure.
final class ActionButton: NSButton {

    var handler: (() -> Void)?

    init(_ title: String, symbol: String? = nil, prominent: Bool = false, handler: (() -> Void)? = nil) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .regular
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imagePosition = .imageLeading
        }
        if prominent { bezelColor = .controlAccentColor }
        target = self
        action = #selector(run)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func run() { handler?() }
}
