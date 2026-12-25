import AppKit
import WindowPilotCore

// MARK: - OverviewPanel

/// What the tab and the app overview have in common: boxes spread over the
/// desktop, a search field and a status line above them, a shelf below.
///
/// The panel covers the screen but stays see-through: only the boxes are
/// frosted, the rest is the desktop, slightly darkened. It takes keyboard focus
/// without activating the app (same recipe as the other panels).
public class OverviewPanel: NSPanel {

    public var onDismissed: (() -> Void)?

    let searchBar = FrostedView()
    let searchField = OverviewSearchField()
    let statusStack = NSStackView()
    let shelfStack = NSStackView()
    private(set) var boxes: [OverviewBoxView] = []
    var selectedID: String?

    private let root = BackdropView()
    private let searchIcon = NSImageView()
    private let statusBar = FrostedView()
    private let scrollView = NSScrollView()
    private let canvas = CanvasView()
    private let shelf: FrostedView
    private let shelfHeight: CGFloat
    /// Sits at the right end of the search bar.
    private let accessory: NSButton?
    private var insets = NSEdgeInsets()

    var rows: [OverviewRowView] { boxes.flatMap(\.rows) }
    /// Everything the arrow keys move through.
    var items: [OverviewItemView] { rows }
    var width: CGFloat { root.bounds.width }

    init(prompt: String, shelfHeight: CGFloat, shelfRadius: CGFloat? = nil, accessory: NSButton? = nil) {
        self.shelfHeight = shelfHeight
        self.accessory = accessory
        shelf = FrostedView(radius: shelfRadius)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.nonactivatingPanel], backing: .buffered, defer: false
        )
        level = .floating
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        buildViews(prompt: prompt)
    }

    public override var canBecomeKey: Bool { true }

    // MARK: Showing

    /// - Parameter prepare: fills the panel once it has the screen's size.
    func present(on screen: NSScreen, dimming: Double, prepare: () -> Void) {
        root.dimming = dimming
        let full = screen.frame, usable = screen.visibleFrame
        insets = NSEdgeInsets(
            top: full.maxY - usable.maxY, left: usable.minX - full.minX,
            bottom: usable.minY - full.minY, right: full.maxX - usable.maxX
        )
        searchField.clear()
        selectedID = nil
        setFrame(full, display: false)
        prepare()
        canvas.scroll(.zero)

        alphaValue = 0
        makeKeyAndOrderFront(nil)
        makeFirstResponder(searchField)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 1
        }
    }

    public func dismiss() {
        guard isVisible else { return }
        orderOut(nil)
        onDismissed?()
    }

    public override func resignKey() {
        super.resignKey()
        // The user went elsewhere (another screen, another app).
        dismiss()
    }

    // MARK: For subclasses

    /// The text in the search field changed.
    func queryChanged() {}
    func enter() {}
    func escape() { dismiss() }
    func commandReturn() {}

    // MARK: Building

    private func buildViews(prompt: String) {
        contentView = root
        root.onClick = { [weak self] in self?.dismiss() }

        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        searchIcon.contentTintColor = .secondaryLabelColor
        searchField.placeholderString = prompt
        searchField.setAccessibilityLabel(prompt)
        searchField.onChange = { [weak self] in self?.queryChanged() }
        searchField.onKey = { [weak self] key in self?.handle(key) ?? false }
        for view in [searchIcon, searchField, accessory].compactMap({ $0 }) { searchBar.addSubview(view) }

        statusStack.orientation = .horizontal
        statusStack.spacing = 10
        statusBar.addSubview(statusStack)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = canvas
        canvas.onClick = { [weak self] in self?.dismiss() }

        shelfStack.orientation = .horizontal
        shelfStack.spacing = 8
        shelf.addSubview(shelfStack)

        for view in [scrollView, searchBar, statusBar, shelf] { root.addSubview(view) }
    }

    func setBoxes(_ boxes: [OverviewBoxView]) {
        self.boxes.forEach { $0.removeFromSuperview() }
        self.boxes = boxes
        boxes.forEach(canvas.addSubview)
    }

    func layoutChrome() {
        let bounds = root.bounds
        let top = bounds.height - insets.top - 28
        let barWidth = min(620, bounds.width - 80)
        searchBar.frame = NSRect(x: (bounds.width - barWidth) / 2, y: top - 48, width: barWidth, height: 48)
        searchIcon.frame = NSRect(x: 18, y: 14, width: 20, height: 20)
        var fieldEnd = barWidth - 18
        if let accessory {
            accessory.sizeToFit()
            accessory.setFrameOrigin(NSPoint(x: barWidth - accessory.frame.width - 14, y: (48 - accessory.frame.height) / 2))
            fieldEnd = accessory.frame.minX - 12
        }
        searchField.frame = NSRect(x: 48, y: 12, width: fieldEnd - 48, height: 24)

        let statusSize = statusStack.fittingSize
        let statusWidth = min(statusSize.width + 32, bounds.width - 80)
        statusBar.frame = NSRect(x: (bounds.width - statusWidth) / 2, y: searchBar.frame.minY - 44, width: statusWidth, height: 34)
        statusStack.frame = NSRect(x: 16, y: 0, width: statusWidth - 32, height: 34)

        shelf.isHidden = shelfStack.arrangedSubviews.isEmpty
        let shelfWidth = min(shelfStack.fittingSize.width + 32, bounds.width - 80)
        shelf.frame = NSRect(x: (bounds.width - shelfWidth) / 2, y: insets.bottom + 20, width: shelfWidth, height: shelfHeight)
        shelfStack.frame = NSRect(x: 16, y: 0, width: shelfWidth - 32, height: shelfHeight)
    }

    /// - Parameter keepingShelfRoom: leave its room free even while it is
    ///   hidden, for a shelf that comes and goes as the user types.
    func layoutBoxes(keepingShelfRoom: Bool = false) {
        let bounds = root.bounds
        let bottom = insets.bottom + 20 + (shelf.isHidden && !keepingShelfRoom ? 0 : shelfHeight + 16)
        let left = insets.left + 40, right = insets.right + 40
        scrollView.frame = NSRect(
            x: left, y: bottom, width: bounds.width - left - right,
            height: max(100, statusBar.frame.minY - 20 - bottom)
        )

        let viewport = scrollView.contentSize
        let layout = OverviewLayout(tabCounts: boxes.map(\.rows.count), width: viewport.width)
        // Sit a little above center when there is room to spare.
        let offset = NSPoint(
            x: max(0, (viewport.width - layout.size.width) / 2),
            y: max(0, (viewport.height - layout.size.height) * 0.35)
        )
        canvas.frame = NSRect(
            x: 0, y: 0, width: viewport.width, height: max(viewport.height, layout.size.height)
        )
        for (view, box) in zip(boxes, layout.boxes) {
            view.frame = box.frame.offsetBy(dx: offset.x, dy: offset.y)
            for (row, frame) in zip(view.rows, box.rows) { row.frame = frame }
        }
    }

    func setStatusViews(_ views: [NSView]) {
        statusStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach(statusStack.addArrangedSubview)
    }

    func statusLabel(_ text: String, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    // MARK: Selection

    /// Shows `selectedID` and which items matter right now.
    func refreshItems(_ emphasis: (OverviewItemView) -> OverviewItemView.Emphasis) {
        for item in items {
            item.emphasis = emphasis(item)
            item.isSelected = item.id == selectedID
        }
    }

    func revealSelection() {
        guard let row = rows.first(where: { $0.isSelected }) else { return }
        row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -40))
    }

    func moveSelection(_ direction: OverviewLayout.Direction) {
        // Skip what the query or an answer has faded out.
        let reachable = items.filter { $0.emphasis != .faded }
        guard !reachable.isEmpty else { return }
        if let current = reachable.firstIndex(where: { $0.isSelected }) {
            let frames = reachable.map { $0.convert($0.bounds, to: canvas) }
            guard let next = OverviewLayout.neighbor(of: current, direction: direction, in: frames) else { return }
            select(reachable[next])
        } else {
            select(reachable[0])
        }
    }

    func select(_ item: OverviewItemView?) {
        selectedID = item?.id
        items.forEach { $0.isSelected = $0 === item }
        revealSelection()
    }

    // MARK: Keys

    private func handle(_ key: OverviewSearchField.Key) -> Bool {
        switch key {
        case .up: moveSelection(.up)
        case .down: moveSelection(.down)
        case .left: moveSelection(.left)
        case .right: moveSelection(.right)
        case .escape: escape()
        case .enter: enter()
        }
        return true
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags == .command else { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 36 || event.keyCode == 76, !searchField.isComposing { commandReturn(); return true }
        // The app has no Edit menu, which is what normally provides these.
        let action: Selector
        switch event.charactersIgnoringModifiers {
        case "a": action = #selector(NSResponder.selectAll(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "x": action = #selector(NSText.cut(_:))
        case "z": action = Selector(("undo:"))
        default: return super.performKeyEquivalent(with: event)
        }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}

// MARK: - Backdrop

/// The see-through layer over the desktop.
private final class BackdropView: NSView {

    var onClick: (() -> Void)?
    var dimming = 0.25 { didSet { layer?.backgroundColor = NSColor.black.withAlphaComponent(dimming).cgColor } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(dimming).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

private final class CanvasView: NSView {
    var onClick: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
