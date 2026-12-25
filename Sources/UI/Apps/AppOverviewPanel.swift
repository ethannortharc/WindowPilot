import AppKit
import WindowPilotCore

// MARK: - AppOverviewPanel

/// Every open window, by desktop, spread over the desktop, with the apps that
/// are not running on a shelf below. Click one to go there or to open it.
public final class AppOverviewPanel: OverviewPanel {

    public struct Content: Equatable {
        public var groups: [AppGroup]
        /// On the shelf before anything is typed.
        public var favorites: [AppEntry]
        /// Every app that could be opened, for the search.
        public var closed: [AppEntry]
        /// Window IDs, last used first.
        public var recent: [UInt32]
        /// Whether macOS lets us read window titles.
        public var hasTitles: Bool

        public init(
            groups: [AppGroup] = [], favorites: [AppEntry] = [], closed: [AppEntry] = [], recent: [UInt32] = [],
            hasTitles: Bool = true
        ) {
            self.groups = groups
            self.favorites = favorites
            self.closed = closed
            self.recent = recent
            self.hasTitles = hasTitles
        }
    }

    public var onOpen: ((AppEntry) -> Void)?
    public var onAllowTitles: (() -> Void)?

    /// Nil until the first look at what is running.
    private var content: Content?
    private var matches: [AppEntry] = []
    private var hint: String?

    private var tiles: [AppTileView] { shelfStack.arrangedSubviews.compactMap { $0 as? AppTileView } }
    override var items: [OverviewItemView] { rows + tiles }

    public init() {
        super.init(prompt: "Find a window, or open an app", shelfHeight: 84, shelfRadius: 18)
        shelfStack.spacing = 0
    }

    // MARK: Public API

    /// - Parameter hint: shown in place of the window count until the user types.
    public func show(on screen: NSScreen, dimming: Double, hint: String? = nil) {
        self.hint = hint
        present(on: screen, dimming: dimming) { rebuild() }
    }

    /// Replace what is shown, keeping the query and the selection.
    public func update(_ content: Content) {
        guard content != self.content else { return }
        self.content = content
        if isVisible { rebuild() }
    }

    // MARK: Building

    private func rebuild() {
        setBoxes((content?.groups ?? []).map { group in
            let rows = group.entries.map { entry in
                let row = OverviewRowView(id: entry.id, title: entry.appName, detail: entry.detail)
                row.iconView.image = AppIcon.image(for: entry)
                row.onClick = { [weak self] in self?.onOpen?(entry) }
                return row
            }
            return OverviewBoxView(name: group.name, rows: rows, unit: "windows", action: group.destination == nil ? nil : .init(
                symbol: "arrow.right.circle", name: "Go to \(group.name)", toolTip: "Go to this desktop",
                run: { [weak self] in
                    guard let self, let entry = group.entrance(recent: self.content?.recent ?? []) else { return }
                    self.onOpen?(entry)
                }
            ))
        })
        refresh(keepingSelection: true)
        layoutBoxes(keepingShelfRoom: true)
    }

    private var isFiltering: Bool {
        let hasQuery = !searchField.query.trimmingCharacters(in: .whitespaces).isEmpty
        // Half-composed letters that match nothing are on their way to other characters.
        return hasQuery && !(matches.isEmpty && searchField.isComposing)
    }

    /// Brings matches, shelf, selection and status in line with the query.
    private func refresh(keepingSelection: Bool = false) {
        let content = content ?? Content()
        matches = AppSearch.rank(
            content.groups.flatMap(\.entries) + content.closed, query: searchField.query, recent: content.recent
        )
        let isFiltering = isFiltering

        rebuildShelf(isFiltering ? matches.filter { !$0.isRunning } : content.favorites)
        let isStillThere = keepingSelection && items.contains { $0.id == selectedID }
        if !isStillThere { selectedID = isFiltering ? matches.first?.id : nil }

        let matching = Set(matches.map(\.id))
        refreshItems { !isFiltering || matching.contains($0.id) ? .normal : .faded }
        refreshStatus()
        if !keepingSelection { revealSelection() }
    }

    private func rebuildShelf(_ entries: [AppEntry]) {
        let capacity = max(1, Int((width - 112) / AppTileView.size.width))
        shelfStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in entries.prefix(capacity) {
            let tile = AppTileView(entry: entry)
            tile.onClick = { [weak self] in self?.onOpen?(entry) }
            shelfStack.addArrangedSubview(tile)
        }
    }

    private func refreshStatus() {
        let text: String
        if !isFiltering, let hint {
            text = hint
        } else if content == nil {
            text = "Looking around…"
        } else if !isFiltering {
            let windows = content?.groups.flatMap(\.entries).filter { $0.window != nil }.count ?? 0
            text = windows == 0 ? "No open windows" : "\(windows) open window\(windows == 1 ? "" : "s")"
        } else if let selected = matches.first(where: { $0.id == selectedID }) {
            // Say what Return will do: going somewhere and starting an app differ.
            let name = [selected.appName, selected.detail].filter { !$0.isEmpty }.joined(separator: " · ")
            text = "↩ \(selected.isRunning ? "go to" : "open") \(name.count > 60 ? name.prefix(60) + "…" : name)"
                + (matches.count > 1 ? "   ↓ next" : "")
        } else {
            text = "No window or app matches"
        }
        var views: [NSView] = [statusLabel(text, color: .secondaryLabelColor)]
        if !isFiltering, content?.hasTitles == false {
            views.append(ActionButton("Show Window Titles…") { [weak self] in self?.onAllowTitles?() })
        }
        setStatusViews(views)
        layoutChrome()
    }

    // MARK: Keys

    override func queryChanged() { refresh() }

    override func moveSelection(_ direction: OverviewLayout.Direction) {
        guard isFiltering, direction == .up || direction == .down else {
            super.moveSelection(direction)
            return
        }
        // While searching, up and down go through the matches, best first,
        // wherever they are on screen.
        let shown = matches.compactMap { match in items.first { $0.id == match.id } }
        guard let current = shown.firstIndex(where: { $0.isSelected }) else { return }
        let next = current + (direction == .down ? 1 : -1)
        guard shown.indices.contains(next) else { return }
        select(shown[next])
        refreshStatus()
    }

    override func enter() {
        items.first { $0.isSelected }?.onClick?()
    }

    override func escape() {
        if searchField.stringValue.isEmpty {
            dismiss()
        } else {
            searchField.clear()
            refresh()
        }
    }
}

// MARK: - AppTileView

/// An app on the shelf: its icon over its name.
final class AppTileView: OverviewItemView {

    static let size = NSSize(width: 84, height: 76)

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")

    init(entry: AppEntry) {
        super.init(id: entry.id, label: "Open \(entry.appName)", toolTip: "Open \(entry.appName)")
        iconView.image = AppIcon.image(for: entry)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.stringValue = entry.appName
        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(nameLabel)
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: (bounds.width - 40) / 2, y: 8, width: 40, height: 40)
        nameLabel.frame = NSRect(x: 8, y: 52, width: bounds.width - 16, height: 15)
    }

    override func refresh() {
        super.refresh()
        nameLabel.textColor = isSelected ? .white : .labelColor
    }
}
