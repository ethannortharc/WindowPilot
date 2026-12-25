import Foundation

// MARK: - TabSettings

/// The tab feature's switches. Everything is off until the user turns it on.
public struct TabSettings {

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The app's own settings, from another process (the CLI).
    public static func ofApp() -> TabSettings {
        TabSettings(defaults: UserDefaults(suiteName: "com.windowpilot.app") ?? .standard)
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: "TabsEnabled") }
        nonmutating set { defaults.set(newValue, forKey: "TabsEnabled") }
    }

    /// Separate from `isEnabled`: titles and addresses leave the Mac only when this is on.
    public var isAIEnabled: Bool {
        get { defaults.bool(forKey: "TabsAIEnabled") }
        nonmutating set { defaults.set(newValue, forKey: "TabsAIEnabled") }
    }

    public var aiService: AIService {
        get { defaults.string(forKey: "TabsAIService").flatMap(AIService.init) ?? .claudeCode }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "TabsAIService") }
    }

    /// As typed, but without secrets, for the current service; each remembers its own.
    public var aiAddress: String {
        get { text("TabsAIAddress") ?? aiService.knownAddresses.first ?? "" }
        nonmutating set { defaults.set(APIAddress.withoutSecrets(newValue), forKey: key("TabsAIAddress")) }
    }

    /// Likewise.
    public var aiModel: String {
        get { text("TabsAIModel") ?? aiService.knownModels.first ?? "" }
        nonmutating set { defaults.set(newValue, forKey: key("TabsAIModel")) }
    }

    private func key(_ name: String) -> String { aiService == .claudeCode ? name : "\(name).\(aiService.rawValue)" }

    private func text(_ name: String) -> String? {
        let text = defaults.string(forKey: key(name))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// Who gets to see titles and addresses, in words.
    public var aiDestination: String {
        guard aiService != .claudeCode else { return "Claude" }
        return (try? APIAddress(aiAddress, for: aiService))?.base.host ?? aiAddress
    }

    /// The chosen service, ready for one question.
    public func aiClient(key: @escaping (String) -> String = APIKeys.read) throws -> AIClient {
        guard aiService != .claudeCode else { return ClaudeCommand(model: aiModel) }
        let address = try APIAddress(aiAddress, for: aiService)
        return APIClient(service: aiService, address: address, key: key(address.origin), model: aiModel)
    }

    /// Domains the user added to the ones a model never sees, subdomains and
    /// all ports included.
    public var hiddenSites: [String] {
        get { Self.parseSites((defaults.stringArray(forKey: "TabsAIHiddenSites") ?? []).joined(separator: " ")).sites }
        nonmutating set { defaults.set(newValue, forKey: "TabsAIHiddenSites") }
    }

    /// How much the overview darkens the desktop, 0...0.8.
    public var dimming: Double {
        get { defaults.object(forKey: "TabsOverviewDimming") as? Double ?? 0.25 }
        nonmutating set { defaults.set(min(0.8, max(0, newValue)), forKey: "TabsOverviewDimming") }
    }

    /// Whether a model may see this tab's title and address. Incognito, mail
    /// and money never; nor anything that is not a web page (local files,
    /// browser pages) or a site the user listed.
    public func modelMaySee(_ tab: BrowserTab) -> Bool {
        let address = tab.address
        guard !tab.isPrivate, address.isWeb else { return false }
        if let topic = TabTopic.of(address), TabTopic.sensitive.contains(topic) { return false }
        return !hiddenSites.contains { address.domain == $0 || address.domain.hasSuffix("." + $0) }
    }

    /// Reads a list of sites as people type it: any separator, whole addresses,
    /// `*.example.com`. What is not a site is returned too: a site the user
    /// believes hidden and that is not must not go unnoticed.
    public static func parseSites(_ text: String) -> (sites: [String], unreadable: [String]) {
        var sites: [String] = [], unreadable: [String] = []
        for entry in text.split(whereSeparator: { $0.isWhitespace || ",;，；、".contains($0) }).map(String.init) {
            var name = entry.lowercased()
            if let scheme = name.range(of: "://") { name = String(name[scheme.upperBound...]) }
            while name.hasPrefix("*") || name.hasPrefix(".") { name.removeFirst() }
            let domain = TabAddress("https://" + name).domain
            let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
            let isSite = domain == "localhost" || (labels.count >= 2 && labels.allSatisfy { label in
                !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            })
            if !isSite { unreadable.append(entry) } else if !sites.contains(domain) { sites.append(domain) }
        }
        return (sites, unreadable)
    }

    /// The same rule for a page that is no longer open.
    public func modelMaySee(_ tab: SavedTab) -> Bool {
        modelMaySee(BrowserTab(id: "", windowID: "", index: 0, title: tab.title, url: tab.url))
    }
}
