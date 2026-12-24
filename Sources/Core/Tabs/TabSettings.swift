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

    /// Model name for the `claude` command.
    public var model: String { defaults.string(forKey: "TabsAIModel") ?? "sonnet" }

    /// Sites the user added to the ones a model never sees.
    public var hiddenSites: [String] {
        get { defaults.stringArray(forKey: "TabsAIHiddenSites") ?? [] }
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
        return !hiddenSites.contains { site in
            let site = TabAddress(TabMatcher.normalize(site.lowercased())).host
            return !site.isEmpty && (address.host == site || address.host.hasSuffix("." + site))
        }
    }

    /// The same rule for a page that is no longer open.
    public func modelMaySee(_ tab: SavedTab) -> Bool {
        modelMaySee(BrowserTab(id: "", windowID: "", index: 0, title: tab.title, url: tab.url))
    }
}
