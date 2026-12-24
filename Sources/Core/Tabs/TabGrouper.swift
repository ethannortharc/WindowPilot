import Foundation

// MARK: - TabGroup

public struct TabGroup: Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let tabs: [BrowserTab]

    public init(name: String, tabs: [BrowserTab]) {
        self.name = name
        self.tabs = tabs
    }
}

// MARK: - TabGrouping

/// A remembered arrangement: ordered group names, each with the page keys that
/// belong to it. Keyed by address rather than tab ID, so it survives a browser
/// restart, and ordered, so a group keeps its place on screen between visits.
public struct TabGrouping: Codable, Equatable {
    public struct Group: Codable, Equatable {
        public var name: String
        public var pages: [String]

        public init(name: String, pages: [String]) {
            self.name = name
            self.pages = pages
        }
    }

    public var groups: [Group]

    public init(groups: [Group] = []) { self.groups = groups }

    public var isEmpty: Bool { groups.isEmpty }
}

// MARK: - TabGrouper

public enum TabGrouper {

    public static let otherName = "Other"
    public static let privateName = "Incognito"

    /// Arrange tabs without any model: a remembered arrangement first, then the
    /// site's topic, then the site itself, then "Other".
    ///
    /// A page the arrangement has never seen joins a remembered group when every
    /// remembered page of its site is in that one group — a second tab of the
    /// same tracker belongs with the first. Sites spread over several groups
    /// give no such hint and fall through.
    public static func arrange(_ tabs: [BrowserTab], remembered: TabGrouping = TabGrouping()) -> [TabGroup] {
        var groupOfPage: [String: String] = [:]
        var groupsOfSite: [String: Set<String>] = [:]
        for group in remembered.groups {
            for page in group.pages {
                groupOfPage[page] = group.name
                groupsOfSite[siteOf(pageKey: page), default: []].insert(group.name)
            }
        }

        var siteCounts: [String: Int] = [:]
        for tab in tabs where !tab.isPrivate { siteCounts[tab.address.site, default: 0] += 1 }

        var members: [String: [BrowserTab]] = [:]
        var siteGroupNames: [String] = []
        for tab in tabs {
            let address = tab.address
            let name: String
            if tab.isPrivate {
                name = privateName
            } else if let known = groupOfPage[address.key] {
                name = known
            } else if address.isWeb, let bySite = groupsOfSite[address.host], bySite.count == 1 {
                name = bySite.first!
            } else if let topic = TabTopic.of(address) {
                name = topic.name
            } else if address.isWeb, siteCounts[address.site, default: 0] >= 2 {
                name = address.site
                if !siteGroupNames.contains(name) { siteGroupNames.append(name) }
            } else {
                name = otherName
            }
            members[name, default: []].append(tab)
        }

        var order: [String] = []
        for name in remembered.groups.map(\.name) + TabTopic.allCases.map(\.name)
            + siteGroupNames + [otherName, privateName] where !order.contains(name) {
            order.append(name)
        }
        return order.compactMap { name in members[name].map { TabGroup(name: name, tabs: $0) } }
    }

    /// Tabs the remembered arrangement does not place: how stale it has become.
    public static func unplaced(_ tabs: [BrowserTab], in remembered: TabGrouping) -> [BrowserTab] {
        let pages = Set(remembered.groups.flatMap(\.pages))
        let sites = Set(pages.map(siteOf(pageKey:)))
        return tabs.filter {
            !$0.isPrivate && !pages.contains($0.address.key) && !sites.contains($0.address.host)
        }
    }

    private static func siteOf(pageKey: String) -> String {
        String(pageKey.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
    }
}

// MARK: - TabSearch

/// Instant local search. Every word of the query must appear somewhere in the
/// tab (title, site, path or group name); results are ranked so that Return on
/// the first one is usually right.
public enum TabSearch {

    public static func rank(_ groups: [TabGroup], query: String) -> [BrowserTab] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        var scored: [(score: Int, order: Int, tab: BrowserTab)] = []
        var order = 0
        for group in groups {
            let groupName = fold(group.name)
            for tab in group.tabs {
                order += 1
                let address = tab.address
                let title = fold(tab.displayTitle), site = fold(address.site), path = fold(address.path)
                var total = 0
                var matchesAll = true
                for word in words {
                    let score = max(
                        titleScore(title, word),
                        site.hasPrefix(word) ? 60 : site.contains(word) ? 40 : 0,
                        groupName.contains(word) ? 20 : 0,
                        path.contains(word) ? 10 : 0
                    )
                    if score == 0 { matchesAll = false; break }
                    total += score
                }
                if matchesAll { scored.append((total, order, tab)) }
            }
        }
        return scored.sorted { ($0.score, -$0.order) > ($1.score, -$1.order) }.map(\.tab)
    }

    private static func titleScore(_ title: String, _ word: String) -> Int {
        guard let range = title.range(of: word) else { return 0 }
        if range.lowerBound == title.startIndex { return 100 }
        let before = title[title.index(before: range.lowerBound)]
        return before.isLetter || before.isNumber ? 50 : 80
    }

    /// Case-, accent- and width-insensitive form (full-width letters typed
    /// through a Chinese input method match their plain counterparts).
    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

// MARK: - TabMatcher

/// Finds the tab that already shows a page, so "open X" can switch instead of
/// opening X a second time.
public enum TabMatcher {

    public static func openTab(for url: String, in tabs: [BrowserTab]) -> BrowserTab? {
        let wanted = TabAddress(normalize(url))
        // An incognito tab is a different session: never a stand-in for a normal page.
        let candidates = tabs.filter { !$0.isPrivate }.sorted { $0.isActive && !$1.isActive }

        if let same = candidates.first(where: { $0.address.key == wanted.key }) { return same }
        guard wanted.isWeb else { return nil }
        // "open mail.google.com" means the mail tab, whatever it is showing.
        if wanted.isSiteRoot {
            return candidates.first { $0.address.host == wanted.host }
        }
        // Without a query of its own, the page itself is what was asked for.
        if wanted.key == wanted.pageKey {
            return candidates.first { $0.address.pageKey == wanted.pageKey }
        }
        return nil
    }

    /// `github.com/x` → `https://github.com/x`; anything with a scheme is left alone.
    public static func normalize(_ url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") || trimmed.hasPrefix("about:") || trimmed.hasPrefix("data:") { return trimmed }
        let local = trimmed.hasPrefix("localhost") || trimmed.hasPrefix("127.0.0.1")
        return (local ? "http://" : "https://") + trimmed
    }
}
