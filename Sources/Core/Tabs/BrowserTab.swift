import Foundation

// MARK: - BrowserTab

/// One browser tab as the browser reports it. `id` and `windowID` are the
/// browser's own scripting identifiers: stable while the browser runs,
/// meaningless after it restarts, and unrelated to CGWindowIDs.
public struct BrowserTab: Identifiable, Equatable {
    public let id: String
    public let windowID: String
    /// 1-based position in its window.
    public let index: Int
    public let title: String
    public let url: String
    /// True for the tab its window is currently showing.
    public let isActive: Bool
    /// Incognito. Never sent to a model and never written to disk.
    public let isPrivate: Bool
    /// The window of an installed web app. It has its own Dock icon and is an
    /// app to the user, not a tab: it can be switched to when its page is asked
    /// for, but is never listed, grouped or closed here.
    public let isWebApp: Bool

    public init(
        id: String, windowID: String, index: Int, title: String, url: String,
        isActive: Bool = false, isPrivate: Bool = false, isWebApp: Bool = false
    ) {
        self.id = id
        self.windowID = windowID
        self.index = index
        self.title = title
        self.url = url
        self.isActive = isActive
        self.isPrivate = isPrivate
        self.isWebApp = isWebApp
    }

    public var address: TabAddress { TabAddress(url) }

    /// What to show as the tab's name: pages that are still loading, or that
    /// never set a title, fall back on their address.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? address.site : trimmed
    }
}

// MARK: - TabAddress

/// A page address taken apart for display, comparison and redaction.
public struct TabAddress: Equatable {
    public let url: String
    public let scheme: String
    /// Lowercased host without a leading `www.` (empty for `about:blank` etc.).
    public let host: String
    /// `host` without its port.
    public let domain: String
    public let path: String
    private let query: [URLQueryItem]
    private let fragment: String

    public init(_ url: String) {
        self.url = url
        let parts = URLComponents(string: url)
        scheme = parts?.scheme?.lowercased() ?? ""
        var host = parts?.host?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        domain = host
        if let port = parts?.port { host += ":\(port)" }
        self.host = host
        path = parts?.path ?? ""
        query = parts?.queryItems ?? []
        fragment = parts?.fragment ?? ""
    }

    public var isWeb: Bool { scheme == "http" || scheme == "https" }

    /// The address as someone would type it: no scheme, `www.` or trailing
    /// slash, everything else untouched. Empty when it is not a web address.
    public var typed: String {
        guard isWeb, let start = url.range(of: "://") else { return "" }
        var text = url[start.upperBound...]
        if text.lowercased().hasPrefix("www.") { text = text.dropFirst(4) }
        while text.hasSuffix("/") { text = text.dropLast() }
        return text.lowercased()
    }

    /// The address for a question to the user: nothing in it is left out
    /// without saying so.
    public var spelledOut: String {
        url.count <= 90 ? url : "\(url.prefix(90))… (\(url.count) characters)"
    }

    /// Short human label: the host for web pages, `chrome://settings` style
    /// for the browser's own pages, "Local file" for files.
    public var site: String {
        if isWeb { return host }
        if scheme == "file" { return "Local file" }
        if scheme.isEmpty { return url }
        return host.isEmpty ? scheme : "\(scheme)://\(host)"
    }

    /// Identity used for "is this page already open": ignores http/https,
    /// `www.`, a trailing slash, tracking parameters and in-page anchors.
    /// Fragments that carry a route (`#/inbox`, `#!/x`) are kept.
    public var key: String {
        guard isWeb else { return url }
        var kept = query.filter { !Self.isTracking($0.name) }
            .map { "\($0.name)=\($0.value ?? "")" }
        kept.sort()
        var key = host + trimmedPath
        if !kept.isEmpty { key += "?" + kept.joined(separator: "&") }
        if fragment.hasPrefix("/") || fragment.hasPrefix("!") { key += "#" + fragment }
        return key
    }

    /// `key` without its query and fragment.
    public var pageKey: String { isWeb ? host + trimmedPath : url }

    public var isSiteRoot: Bool {
        isWeb && trimmedPath.isEmpty && query.isEmpty && fragment.isEmpty
    }

    /// What may leave this Mac: host and path only. Query, fragment and
    /// credentials are dropped, and path segments that look like tokens
    /// (long, with digits) are blanked out.
    public var redacted: String {
        guard isWeb else { return site }
        let segments = trimmedPath.split(separator: "/", omittingEmptySubsequences: false)
            .map { segment -> String in
                let looksLikeToken = segment.count >= 20
                    && segment.contains(where: \.isNumber)
                    && !segment.contains("-") && !segment.contains("_") && !segment.contains("%")
                return looksLikeToken ? "…" : String(segment)
            }
        return host + segments.joined(separator: "/")
    }

    private var trimmedPath: String {
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        return p
    }

    private static func isTracking(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix("utm_") || ["fbclid", "gclid", "dclid", "msclkid", "igshid", "mc_cid", "mc_eid", "ref_src", "spm"].contains(n)
    }
}
