import AppKit
import WindowPilotCore

// MARK: - TabOverviewPanel

/// Every open page, grouped, spread over the desktop. Click one to go there.
public final class TabOverviewPanel: OverviewPanel {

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

    // MARK: State

    private var content = Content()
    private var icons: [String: NSImage] = [:]
    private var status = Status.idle
    private var marked: Set<String> = []
    private var matches: [BrowserTab] = []
    private var isAIEnabled = false
    private var questionShown = Date.distantPast

    private let sortButton: ActionButton
    private var tabRows: [TabRowView] { rows.compactMap { $0 as? TabRowView } }

    // MARK: Init

    public init() {
        sortButton = ActionButton("Sort", symbol: "sparkles")
        super.init(prompt: "Find a page, or say what you want", shelfHeight: 44, accessory: sortButton)
        sortButton.handler = { [weak self] in self?.onSort?() }
        sortButton.toolTip = "Let Claude arrange all tabs into groups"
    }

    // MARK: Public API

    public func show(on screen: NSScreen, dimming: Double, isAIEnabled: Bool) {
        self.isAIEnabled = isAIEnabled
        present(on: screen, dimming: dimming) {
            marked = []
            status = .idle
            rebuild()
        }
    }

    /// Replace what is shown, keeping the query, selection and marks.
    public func update(_ content: Content) {
        self.content = content
        if isVisible { rebuild() }
    }

    /// Icons by tab ID.
    public func setIcons(_ icons: [String: NSImage]) {
        self.icons = icons
        for row in tabRows { row.setIcon(icons[row.tab.id]) }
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

    private func rebuild() {
        setBoxes(content.groups.map { group in
            let rows = group.tabs.map { tab in
                let row = TabRowView(tab: tab, icon: icons[tab.id])
                row.onClick = { [weak self] in self?.onOpenTab?(tab) }
                row.onClose = { [weak self] in self?.onCloseTab?(tab) }
                return row
            }
            // Incognito pages are never written down, so there is nothing to put away.
            let canPutAway = !group.tabs.allSatisfy(\.isPrivate)
            return OverviewBoxView(name: group.name, rows: rows, unit: "tabs", action: canPutAway ? .init(
                symbol: "archivebox", name: "Put away \(group.name)",
                toolTip: "Put away: save these pages and close them",
                run: { [weak self] in self?.onPutAway?(group) }
            ) : nil)
        })
        rebuildShelf()
        rebuildStatus()
        layoutChrome()
        layoutBoxes()
        queryChanged(resettingSelection: false)
    }

    private func rebuildStatus() {
        switch status {
        case .idle:
            let text: String
            if !isFiltering {
                let tabs = content.tabCount, groups = content.groups.count
                text = tabs == 0 ? "No open tabs"
                    : "\(tabs) tab\(tabs == 1 ? "" : "s") in \(groups) group\(groups == 1 ? "" : "s")"
            } else if matches.isEmpty {
                text = "No tab matches. Press Return to ask Claude"
            } else {
                text = "\(matches.count) match\(matches.count == 1 ? "" : "es")   ↩ go   ⌘↩ ask Claude"
            }
            setStatusViews([statusLabel(text, color: .secondaryLabelColor)])
        case .working(let text):
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            setStatusViews([spinner, statusLabel(text), ActionButton("Cancel") { [weak self] in self?.onCancelWork?() }])
        case .message(let text):
            setStatusViews([statusLabel(text)])
        case .confirm(let text, let action, let onConfirm):
            setStatusViews([
                statusLabel(text),
                ActionButton("Cancel") { [weak self] in self?.declineConfirmation() },
                ActionButton(action, prominent: true, handler: onConfirm),
            ])
        }
        sortButton.isEnabled = { if case .working = status { return false } else { return content.tabCount > 0 } }()
    }

    private func rebuildShelf() {
        shelfStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var remaining = width - 320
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

    override func queryChanged() { queryChanged(resettingSelection: true) }

    private func queryChanged(resettingSelection: Bool) {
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
        refreshItems { row in
            if isTyping { return matching.contains(row.id) ? .normal : .faded }
            if !marked.isEmpty { return marked.contains(row.id) ? .marked : .faded }
            return .normal
        }
    }

    // MARK: Keys

    override func enter() {
        if case .confirm(_, _, let onConfirm) = status {
            // A second tap of the Return that asked is not an answer.
            if Date().timeIntervalSince(questionShown) > 0.6 { onConfirm() }
            return
        }
        if let row = tabRows.first(where: { $0.isSelected }) {
            onOpenTab?(row.tab)
        } else {
            ask()
        }
    }

    override func commandReturn() { ask() }

    private func ask() {
        let request = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        if case .working = status { return }
        onAsk?(request)
    }

    /// One step back at a time: work, question, text, marks, then the overview.
    override func escape() {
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
