import Foundation

// MARK: - TabService

/// Tab operations as the rest of the program uses them: the browser plus the
/// memory of what was closed. Shared by the app and the CLI. Blocking — see
/// ChromeBridge.
public final class TabService {

    public let browser: TabBrowser
    public let store: TabStore

    public init(browser: TabBrowser = ChromeBridge(), store: TabStore = TabStore(fileURL: TabStore.defaultFileURL())) {
        self.browser = browser
        self.store = store
    }

    public struct Snapshot {
        public let tabs: [BrowserTab]
        public let groups: [TabGroup]
        public let contents: TabStore.Contents

        /// Web apps are left out: see BrowserTab.isWebApp.
        public init(tabs: [BrowserTab], contents: TabStore.Contents) {
            let tabs = tabs.filter { !$0.isWebApp }
            self.tabs = tabs
            self.contents = contents
            groups = TabGrouper.arrange(tabs, remembered: contents.grouping)
        }

        public func groupName(of tab: BrowserTab) -> String {
            groups.first { $0.tabs.contains { $0.id == tab.id } }?.name ?? TabGrouper.otherName
        }
    }

    public func snapshot() throws -> Snapshot {
        Snapshot(tabs: try browser.tabs(), contents: store.load())
    }

    // MARK: Going to a page

    /// Shows the tab in its window and returns the system window to focus.
    public func show(_ tab: BrowserTab) throws -> WindowInfo? {
        try browser.activate(tab)
        return try browser.systemWindow(for: tab.windowID, title: tab.title)
    }

    public enum OpenResult: Equatable {
        case switched(BrowserTab)
        case opened(windowID: String)
    }

    /// Switches to the page when it is already open; opens it otherwise. Only
    /// web pages are opened: scripts, local files and browser commands are not.
    public func open(_ url: String) throws -> (result: OpenResult, window: WindowInfo?) {
        if let tab = TabMatcher.openTab(for: url, in: try browser.tabs()) {
            return (.switched(tab), try show(tab))
        }
        let url = TabMatcher.normalize(url), address = TabAddress(url)
        guard address.isWeb, !address.host.isEmpty else { throw TabBrowserError.notWeb }
        let windowID = try browser.open(url: url, inWindow: nil)
        return (.opened(windowID: windowID), try browser.systemWindow(for: windowID, title: ""))
    }

    // MARK: Closing and bringing back

    /// Closes tabs and remembers them. The record is written first: a crash or
    /// a refused close leaves a page listed twice, never lost. Incognito tabs
    /// are closed without a record.
    ///
    /// `tabs` is what the user saw, possibly a while ago. What is closed and
    /// recorded is what is there now; a tab that has moved on to another page
    /// stops the whole thing before it starts.
    ///
    /// - Returns: the record as it stands, or nil when nothing was recorded.
    @discardableResult
    public func close(_ tabs: [BrowserTab], as kind: SavedSet.Kind, name: String) throws -> SavedSet? {
        let tabs = try current(tabs)
        let recorded = tabs.filter { !$0.isPrivate }
        let set = SavedSet(kind: kind, name: name, tabs: recorded.map(SavedTab.init))
        if !recorded.isEmpty { try store.update { $0.sets.append(set) } }

        var closed: Set<String> = []
        var failure: Error?
        for tab in tabs {
            do {
                try browser.close(tab)
                closed.insert(tab.id)
            } catch TabBrowserError.gone {
                closed.insert(tab.id)
            } catch {
                failure = error
                break
            }
        }

        guard closed.count < tabs.count else { return recorded.isEmpty ? nil : set }
        let kept = recorded.filter { closed.contains($0.id) }.map(SavedTab.init)
        try store.update { contents in
            contents.sets.removeAll { $0.id == set.id && kept.isEmpty }
            if let i = contents.sets.firstIndex(where: { $0.id == set.id }) { contents.sets[i].tabs = kept }
        }
        throw failure ?? TabBrowserError.gone
    }

    /// These tabs as they are now, each once, without those closed meanwhile.
    private func current(_ tabs: [BrowserTab]) throws -> [BrowserTab] {
        let live = Dictionary(try browser.tabs().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        let found = try tabs.filter { seen.insert($0.id).inserted }.compactMap { tab -> BrowserTab? in
            guard let now = live[tab.id] else { return nil }
            if now.isWebApp { throw TabBrowserError.isWebApp }
            if now.address.key != tab.address.key { throw TabBrowserError.changed }
            return now
        }
        if found.isEmpty { throw TabBrowserError.gone }
        return found
    }

    /// Reopens a saved set, skipping pages that are open again already, and
    /// forgets it. Returns the window that shows them.
    @discardableResult
    public func restore(setID: String) throws -> WindowInfo? {
        guard let set = store.load().sets.first(where: { $0.id == setID }) else { throw TabBrowserError.gone }
        let open = try browser.tabs()
        var windowID: String?
        var remaining = set.tabs
        defer {
            // Keep whatever could not be reopened.
            _ = try? store.update { contents in
                guard let i = contents.sets.firstIndex(where: { $0.id == setID }) else { return }
                if remaining.isEmpty { contents.sets.remove(at: i) } else { contents.sets[i].tabs = remaining }
            }
        }
        for tab in set.tabs {
            let key = TabAddress(tab.url).key
            if let existing = open.first(where: { !$0.isPrivate && $0.address.key == key }) {
                windowID = windowID ?? existing.windowID
            } else {
                windowID = try browser.open(url: tab.url, inWindow: tab.windowID ?? windowID)
            }
            remaining.removeFirst()
        }
        return try windowID.flatMap { try browser.systemWindow(for: $0, title: "") }
    }

    // MARK: Groups

    /// Remember an arrangement. Pages it does not mention keep the group they
    /// had, unless this is a sort of everything (`replacing`).
    public func remember(_ groups: [(name: String, tabs: [BrowserTab])], replacing: Bool = false) throws {
        try store.update { $0.grouping = Self.merge(groups, into: replacing ? TabGrouping() : $0.grouping) }
    }

    static func merge(_ groups: [(name: String, tabs: [BrowserTab])], into old: TabGrouping) -> TabGrouping {
        let placed = groups.map { group in
            TabGrouping.Group(
                name: group.name,
                pages: group.tabs.filter { !$0.isPrivate }.map { $0.address.key }
            )
        }
        let moved = Set(placed.flatMap(\.pages))
        var result: [TabGrouping.Group] = old.groups.map {
            TabGrouping.Group(name: $0.name, pages: $0.pages.filter { !moved.contains($0) })
        }
        for group in placed {
            if let i = result.firstIndex(where: { $0.name == group.name }) {
                result[i].pages += group.pages
            } else {
                result.append(group)
            }
        }
        return TabGrouping(groups: result.filter { !$0.pages.isEmpty })
    }
}
