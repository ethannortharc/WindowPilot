import AppKit
import WindowPilotCore

// MARK: - TabOverviewPanel

/// Every open page, grouped, spread over the desktop. Click one to go there.
///
/// The panel covers the screen but stays see-through: only the group boxes are
/// frosted, the rest is the desktop, slightly darkened. It takes keyboard focus
/// without activating the app (same recipe as the other panels).
public final class TabOverviewPanel: NSPanel {

    // MARK: Model

    public struct Content {
        public var groups: [TabGroup]
        public var putAway: [SavedSet]
        public var closed: [SavedSet]

        public init(groups: [TabGroup] = [], putAway: [SavedSet] = [], closed: [SavedSet] = []) {
            self.groups = groups
            self.putAway = putAway
            self.closed = closed
        }

        var tabCount: Int { groups.reduce(0) { $0 + $1.tabs.count } }
    }

    public enum Status {
        /// Tab count and key hints.
        case idle
        case working(String)
        case message(String)
        case confirm(String, action: String, onConfirm: () -> Void)
    }

    // MARK: Callbacks

    public var onOpenTab: ((BrowserTab) -> Void)?
    public var onCloseTab: ((BrowserTab) -> Void)?
    public var onPutAway: ((TabGroup) -> Void)?
    public var onRestore: ((SavedSet) -> Void)?
    /// A request in the user's own words.
    public var onAsk: ((String) -> Void)?
    public var onSort: (() -> Void)?
    /// Esc or Cancel while `.working`.
    public var onCancelWork: (() -> Void)?
    public var onDismissed: (() -> Void)?

    // MARK: State

    private var content = Content()
    private var icons: [String: NSImage] = [:]
    private var status = Status.idle
    private var marked: Set<String> = []
    private var matches: [BrowserTab] = []
    private var selectedID: String?
    private var isAIEnabled = false
    private var insets = NSEdgeInsets()
    private var questionShown = Date.distantPast

    // MARK: Views

    private let root = BackdropView()
    private let searchBar = FrostedView()
    private let searchField = OverviewSearchField()
    private let searchIcon = NSImageView()
    private let sortButton = ActionButton("Sort", symbol: "sparkles")
    private let statusBar = FrostedView()
    private let statusStack = NSStackView()
    private let scrollView = NSScrollView()
    private let canvas = CanvasView()
    private let shelf = FrostedView()
    private let shelfStack = NSStackView()
    private var groupViews: [TabGroupView] = []

    private var rows: [TabRowView] { groupViews.flatMap(\.rows) }

    // MARK: Init

    public init() {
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
        buildViews()
    }

    public override var canBecomeKey: Bool { true }

    // MARK: Public API

    public func show(on screen: NSScreen, dimming: Double, isAIEnabled: Bool) {
        self.isAIEnabled = isAIEnabled
        root.dimming = dimming
        let full = screen.frame, usable = screen.visibleFrame
        insets = NSEdgeInsets(
            top: full.maxY - usable.maxY, left: usable.minX - full.minX,
            bottom: usable.minY - full.minY, right: full.maxX - usable.maxX
        )
        searchField.clear()
        marked = []
        selectedID = nil
        status = .idle
        setFrame(full, display: false)
        rebuild()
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

    /// Replace what is shown, keeping the query, selection and marks.
    public func update(_ content: Content) {
        self.content = content
        if isVisible { rebuild() }
    }

    /// Icons by tab ID.
    public func setIcons(_ icons: [String: NSImage]) {
        self.icons = icons
        for row in rows { row.setIcon(icons[row.tab.id]) }
    }

    public func setStatus(_ status: Status) {
        self.status = status
        if case .confirm = status { questionShown = Date() }
        rebuildStatus()
        layoutChrome()
    }

    /// Point out tabs: the rest fade back. Empty to clear.
    public func mark(_ tabs: [BrowserTab]) {
        searchField.clear()
        marked = Set(tabs.map(\.id))
        matches = []
        selectedID = tabs.first?.id
        refreshRows()
        revealSelection()
    }

    public func setAIEnabled(_ enabled: Bool) {
        isAIEnabled = enabled
        rebuildStatus()
        layoutChrome()
    }

    // MARK: Building

    private func buildViews() {
        contentView = root
        root.onClick = { [weak self] in self?.dismiss() }

        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        searchIcon.contentTintColor = .secondaryLabelColor
        searchField.placeholderString = "Find a page, or say what you want"
        searchField.setAccessibilityLabel("Find a page, or say what you want")
        searchField.onChange = { [weak self] in self?.queryChanged() }
        searchField.onKey = { [weak self] key in self?.handle(key) ?? false }
        sortButton.handler = { [weak self] in self?.onSort?() }
        sortButton.toolTip = "Let Claude arrange all tabs into groups"
        for view in [searchIcon, searchField, sortButton] { searchBar.addSubview(view) }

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

    private func rebuild() {
        groupViews.forEach { $0.removeFromSuperview() }
        groupViews = content.groups.map { group in
            let rows = group.tabs.map { tab in
                let row = TabRowView(tab: tab, icon: icons[tab.id])
                row.onClick = { [weak self] in self?.onOpenTab?(tab) }
                row.onClose = { [weak self] in self?.onCloseTab?(tab) }
                return row
            }
            let view = TabGroupView(group: group, rows: rows)
            view.onPutAway = { [weak self] in self?.onPutAway?(group) }
            canvas.addSubview(view)
            return view
        }
        rebuildShelf()
        rebuildStatus()
        layoutChrome()
        layoutGroups()
        queryChanged(resettingSelection: false)
    }

    private func layoutChrome() {
        let bounds = root.bounds
        let top = bounds.height - insets.top - 28
        let barWidth = min(620, bounds.width - 80)
        searchBar.frame = NSRect(x: (bounds.width - barWidth) / 2, y: top - 48, width: barWidth, height: 48)
        searchIcon.frame = NSRect(x: 18, y: 14, width: 20, height: 20)
        sortButton.sizeToFit()
        let sortWidth = sortButton.frame.width
        sortButton.setFrameOrigin(NSPoint(x: barWidth - sortWidth - 14, y: (48 - sortButton.frame.height) / 2))
        searchField.frame = NSRect(x: 48, y: 12, width: barWidth - 48 - sortWidth - 26, height: 24)

        let statusSize = statusStack.fittingSize
        let statusWidth = min(statusSize.width + 32, bounds.width - 80)
        statusBar.frame = NSRect(x: (bounds.width - statusWidth) / 2, y: searchBar.frame.minY - 44, width: statusWidth, height: 34)
        statusStack.frame = NSRect(x: 16, y: 0, width: statusWidth - 32, height: 34)

        shelf.isHidden = shelfStack.arrangedSubviews.isEmpty
        let shelfWidth = min(shelfStack.fittingSize.width + 32, bounds.width - 80)
        shelf.frame = NSRect(x: (bounds.width - shelfWidth) / 2, y: insets.bottom + 20, width: shelfWidth, height: 44)
        shelfStack.frame = NSRect(x: 16, y: 0, width: shelfWidth - 32, height: 44)

        let bottom = shelf.isHidden ? insets.bottom + 20 : shelf.frame.maxY + 16
        let left = insets.left + 40, right = insets.right + 40
        scrollView.frame = NSRect(
            x: left, y: bottom, width: bounds.width - left - right,
            height: max(100, statusBar.frame.minY - 20 - bottom)
        )
    }

    private func layoutGroups() {
        let viewport = scrollView.contentSize
        let layout = OverviewLayout(tabCounts: content.groups.map(\.tabs.count), width: viewport.width)
        // Sit a little above center when there is room to spare.
        let offset = NSPoint(
            x: max(0, (viewport.width - layout.size.width) / 2),
            y: max(0, (viewport.height - layout.size.height) * 0.35)
        )
        canvas.frame = NSRect(
            x: 0, y: 0, width: viewport.width, height: max(viewport.height, layout.size.height)
        )
        for (view, box) in zip(groupViews, layout.boxes) {
            view.frame = box.frame.offsetBy(dx: offset.x, dy: offset.y)
            for (row, frame) in zip(view.rows, box.rows) { row.frame = frame }
        }
    }

    private func rebuildStatus() {
        statusStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        func label(_ text: String, color: NSColor = .labelColor) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 13)
            label.textColor = color
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return label
        }

        switch status {
        case .idle:
            if !isFiltering {
                let tabs = content.tabCount, groups = content.groups.count
                statusStack.addArrangedSubview(label(
                    tabs == 0 ? "No open tabs"
                        : "\(tabs) tab\(tabs == 1 ? "" : "s") in \(groups) group\(groups == 1 ? "" : "s")",
                    color: .secondaryLabelColor
                ))
            } else if matches.isEmpty {
                statusStack.addArrangedSubview(label("No tab matches. Press Return to ask Claude", color: .secondaryLabelColor))
            } else {
                statusStack.addArrangedSubview(label(
                    "\(matches.count) match\(matches.count == 1 ? "" : "es")   ↩ go   ⌘↩ ask Claude", color: .secondaryLabelColor
                ))
            }
        case .working(let text):
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            statusStack.addArrangedSubview(spinner)
            statusStack.addArrangedSubview(label(text))
            statusStack.addArrangedSubview(ActionButton("Cancel") { [weak self] in self?.onCancelWork?() })
        case .message(let text):
            statusStack.addArrangedSubview(label(text))
        case .confirm(let text, let action, let onConfirm):
            statusStack.addArrangedSubview(label(text))
            statusStack.addArrangedSubview(ActionButton("Cancel") { [weak self] in self?.declineConfirmation() })
            statusStack.addArrangedSubview(ActionButton(action, prominent: true, handler: onConfirm))
        }
        sortButton.isEnabled = { if case .working = status { return false } else { return content.tabCount > 0 } }()
    }

    private func rebuildShelf() {
        shelfStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var remaining = root.bounds.width - 320
        var overflow: [SavedSet] = []
        for set in content.putAway.reversed() {
            let chip = ActionButton("\(set.name)  \(set.tabs.count)", symbol: "archivebox") { [weak self] in
                self?.onRestore?(set)
            }
            chip.toolTip = "Reopen: " + set.tabs.prefix(6).map(\.title).joined(separator: ", ")
            let width = chip.fittingSize.width + shelfStack.spacing
            if overflow.isEmpty, remaining >= width {
                remaining -= width
                shelfStack.addArrangedSubview(chip)
            } else {
                overflow.append(set)
            }
        }
        if !overflow.isEmpty {
            shelfStack.addArrangedSubview(menuButton("\(overflow.count) more", sets: overflow))
        }
        if !content.closed.isEmpty {
            shelfStack.addArrangedSubview(menuButton("Recently closed", sets: Array(content.closed.reversed().prefix(20))))
        }
    }

    private func menuButton(_ title: String, sets: [SavedSet]) -> ActionButton {
        let button = ActionButton(title, symbol: "clock.arrow.circlepath")
        button.handler = { [weak self, weak button] in
            guard let self, let button else { return }
            let menu = NSMenu()
            for set in sets {
                let item = SetMenuItem(set: set) { [weak self] in self?.onRestore?(set) }
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 6), in: button)
        }
        return button
    }

    // MARK: Query and selection

    /// Whether the text narrows down what is shown. Half-composed letters that
    /// match nothing do not: they are probably on their way to other characters.
    private var isFiltering: Bool {
        let hasQuery = !searchField.query.trimmingCharacters(in: .whitespaces).isEmpty
        return hasQuery && !(matches.isEmpty && searchField.isComposing)
    }

    private func queryChanged(resettingSelection: Bool = true) {
        matches = TabSearch.rank(content.groups, query: searchField.query)
        let isTyping = isFiltering
        if resettingSelection {
            // Typing replaces whatever an earlier answer pointed out.
            if isTyping { marked = [] }
            selectedID = isTyping ? matches.first?.id : nil
            switch status {
            // Typing on means "not that": Return must not confirm a question
            // the user has stopped looking at.
            case .message, .confirm: status = .idle
            default: break
            }
        }
        refreshRows()
        if case .idle = status { setStatus(.idle) }
        if resettingSelection { revealSelection() }
    }

    private func refreshRows() {
        let isTyping = isFiltering
        let matching = Set(matches.map(\.id))
        for row in rows {
            if isTyping {
                row.emphasis = matching.contains(row.tab.id) ? .normal : .faded
            } else if !marked.isEmpty {
                row.emphasis = marked.contains(row.tab.id) ? .marked : .faded
            } else {
                row.emphasis = .normal
            }
            row.isSelected = row.tab.id == selectedID
        }
    }

    private func revealSelection() {
        guard let row = rows.first(where: { $0.isSelected }) else { return }
        row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -40))
    }

    private func moveSelection(_ direction: OverviewLayout.Direction) {
        // Skip what the query or an answer has faded out.
        let reachable = rows.filter { $0.emphasis != .faded }
        guard !reachable.isEmpty else { return }
        if let current = reachable.firstIndex(where: { $0.isSelected }) {
            let frames = reachable.map { $0.convert($0.bounds, to: canvas) }
            guard let next = OverviewLayout.neighbor(of: current, direction: direction, in: frames) else { return }
            selectedID = reachable[next].tab.id
        } else {
            selectedID = reachable[0].tab.id
        }
        refreshRows()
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

    private func enter() {
        if case .confirm(_, _, let onConfirm) = status {
            // A second tap of the Return that asked is not an answer.
            if Date().timeIntervalSince(questionShown) > 0.6 { onConfirm() }
            return
        }
        if let row = rows.first(where: { $0.isSelected }) {
            onOpenTab?(row.tab)
        } else {
            ask()
        }
    }

    private func ask() {
        let request = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        if case .working = status { return }
        onAsk?(request)
    }

    /// One step back at a time: work, question, text, marks, then the overview.
    private func escape() {
        switch status {
        case .working: onCancelWork?(); return
        case .confirm: declineConfirmation(); return
        default: break
        }
        if !searchField.stringValue.isEmpty {
            searchField.clear()
            queryChanged()
        } else if !marked.isEmpty {
            marked = []
            selectedID = nil
            refreshRows()
            setStatus(.idle)
        } else {
            dismiss()
        }
    }

    private func declineConfirmation() {
        marked = []
        selectedID = nil
        refreshRows()
        setStatus(.idle)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags == .command else { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 36 || event.keyCode == 76, !searchField.isComposing { ask(); return true }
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

    public override func resignKey() {
        super.resignKey()
        // The user went elsewhere (another screen, another app).
        dismiss()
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

private final class SetMenuItem: NSMenuItem {

    private let handler: () -> Void

    init(set: SavedSet, handler: @escaping () -> Void) {
        self.handler = handler
        let title = set.tabs.count == 1 ? set.tabs[0].title : "\(set.name) (\(set.tabs.count))"
        super.init(title: title.count > 70 ? title.prefix(70) + "…" : title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
