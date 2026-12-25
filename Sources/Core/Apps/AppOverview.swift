import Foundation

// MARK: - Model

/// A running app, as the App layer reads it from the system (Core has no AppKit).
public struct RunningApp: Equatable {
    public let pid: Int32
    public let name: String
    public let bundleIdentifier: String?
    public let path: String?
    /// Has a Dock icon. Others are menu bar extras and helpers.
    public let isRegular: Bool
    public let isHidden: Bool

    public init(pid: Int32, name: String, bundleIdentifier: String?, path: String?, isRegular: Bool, isHidden: Bool) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.path = path
        self.isRegular = isRegular
        self.isHidden = isHidden
    }
}

/// Something to go to: a window, an app running without one, or an app that
/// is not running yet.
public struct AppEntry: Identifiable, Equatable {
    public let id: String
    public let appName: String
    /// The window's title, where it says more than the app's name.
    public let detail: String
    public let path: String?
    /// Nil: open the app itself.
    public let window: WindowInfo?
    public let isRunning: Bool
    let names: [AppName]
}

/// One box of the overview.
public struct AppGroup: Equatable {
    public let name: String
    public let entries: [AppEntry]
    /// The desktop this box stands for, when it is one the user is not on.
    public let destination: UInt64?

    init(name: String, entries: [AppEntry], destination: UInt64? = nil) {
        self.name = name
        self.entries = entries
        self.destination = destination
    }

    /// The window to arrive at when going to this desktop: the one used last.
    /// - Parameter recent: window IDs, last used first.
    public func entrance(recent: [UInt32]) -> AppEntry? {
        recent.lazy.compactMap { id in entries.first { $0.window?.id == id } }.first ?? entries.first
    }
}

// MARK: - AppGrouper

/// Arranges what is running by where it is: a box per desktop, then full
/// screen, then what is out of sight. The order never depends on what was used
/// last, so everything stays where the user remembers it.
public enum AppGrouper {

    public static func groups(
        windows apps: [AppNode], running: [RunningApp], desktops map: DesktopMap,
        displayNames: [String: String] = [:], installed: [InstalledApp] = []
    ) -> [AppGroup] {
        let byPID = Dictionary(running.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary(installed.map { ($0.path, $0.names) }, uniquingKeysWith: { first, _ in first })
        let namesByID = Dictionary(
            installed.compactMap { app in app.bundleIdentifier.map { ($0, app.names) } }, uniquingKeysWith: { first, _ in first }
        )

        func entry(_ app: RunningApp, _ window: WindowInfo?) -> AppEntry {
            let title = window.map(\.title) ?? ""
            let known = app.path.flatMap { names[$0] } ?? app.bundleIdentifier.flatMap { namesByID[$0] } ?? []
            return AppEntry(
                id: window.map { "w\($0.id)" } ?? "p\(app.pid)", appName: app.name,
                // "Untitled" is what the enumerator calls a window it cannot read.
                detail: title == app.name || title == "Untitled" ? "" : title,
                path: app.path, window: window, isRunning: true, names: [AppName(app.name)] + known
            )
        }

        var onDesktop: [UInt64: [AppEntry]] = [:]
        var aside: [AppEntry] = [], unplaced: [AppEntry] = []
        var withWindows = Set<Int32>(), pathsWithWindows = Set<String>()
        for node in apps {
            guard let app = byPID[node.id] else { continue }
            // Helpers draw nameless surfaces of their own; a menu bar app's
            // real window has a title.
            let windows = app.isRegular ? node.windows : node.windows.filter { $0.title != "Untitled" }
            for window in windows {
                withWindows.insert(app.pid)
                app.path.map { _ = pathsWithWindows.insert($0) }
                if window.state == .minimized || app.isHidden {
                    aside.append(entry(app, window))
                } else if let desktop = map.desktop(of: window.id) {
                    onDesktop[desktop.id, default: []].append(entry(app, window))
                } else {
                    unplaced.append(entry(app, window))
                }
            }
        }

        let displays = Set(map.desktops.map(\.display))
        var groups = map.desktops.filter { $0.number != nil }.map { desktop -> AppGroup in
            var name = "Desktop \(desktop.number ?? 0)"
            if displays.count > 1, let display = displayNames[desktop.display] { name += " · \(display)" }
            return AppGroup(
                name: name, entries: sorted(onDesktop[desktop.id] ?? []),
                destination: desktop.isCurrent ? nil : desktop.id
            )
        }
        groups.append(AppGroup(
            name: "Full Screen",
            entries: map.desktops.filter { $0.number == nil }.flatMap { sorted(onDesktop[$0.id] ?? []) }
        ))
        groups.append(AppGroup(
            name: map.desktops.isEmpty ? "Windows" : "Other Windows", entries: sorted(unplaced)
        ))
        groups.append(AppGroup(name: "Minimized or Hidden", entries: sorted(aside)))
        // A second copy of an app that has windows (an automated browser, say)
        // is nothing the user could go to.
        let idle = running.filter { app in
            app.isRegular && !withWindows.contains(app.pid) && !(app.path.map(pathsWithWindows.contains) ?? false)
        }
        groups.append(AppGroup(name: "No Open Window", entries: sorted(idle.map { entry($0, nil) })))
        return groups.filter { !$0.entries.isEmpty }
    }

    /// Apps to open: installed, and not in one of the boxes. Menu bar apps
    /// without a window count: opening them again brings one up.
    public static func closed(
        _ installed: [InstalledApp], running: [RunningApp], groups: [AppGroup] = []
    ) -> [AppEntry] {
        let shown = Set(groups.flatMap(\.entries).compactMap(\.path))
        let running = running.filter { $0.isRegular || shown.contains($0.path ?? "") }
        let known = Set(installed.map(\.path))
        let paths = Set(running.compactMap(\.path))
        // Safari and a few others run from a path that no folder lists.
        let elsewhere = Set(running.filter { !known.contains($0.path ?? "") }.compactMap(\.bundleIdentifier))
        return installed
            .filter { !paths.contains($0.path) && !($0.bundleIdentifier.map(elsewhere.contains) ?? false) }
            .map {
                AppEntry(
                    id: $0.path, appName: $0.name, detail: "", path: $0.path,
                    window: nil, isRunning: false, names: $0.names
                )
            }
    }

    private static func sorted(_ entries: [AppEntry]) -> [AppEntry] {
        // Window IDs grow as windows open: unlike titles, they never reorder.
        entries.sorted {
            switch $0.appName.localizedStandardCompare($1.appName) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return ($0.window?.id ?? 0) < ($1.window?.id ?? 0)
            }
        }
    }
}

// MARK: - AppSearch

/// Instant search over windows and apps together, best match first. An app's
/// name counts for more than a window title that mentions it: "figma" opens
/// Figma even while a browser shows a page about it.
public enum AppSearch {

    /// - Parameter recent: window IDs, last used first; settles ties.
    public static func rank(_ entries: [AppEntry], query: String, recent: [UInt32] = []) -> [AppEntry] {
        let words = TabSearch.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let recency = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: min)

        var scored: [(score: Int, recency: Int, order: Int, entry: AppEntry)] = []
        for (order, entry) in entries.enumerated() {
            let title = TabSearch.fold(entry.detail)
            var total = entry.isRunning ? 5 : 0
            var matchesAll = true
            for word in words {
                let score = max(
                    entry.names.map { $0.score(word) }.max() ?? 0,
                    TabSearch.titleScore(title, word) * 2 / 5
                )
                if score == 0 { matchesAll = false; break }
                total += score
            }
            guard matchesAll else { continue }
            scored.append((total, entry.window.flatMap { recency[$0.id] } ?? .max, order, entry))
        }
        return scored
            .sorted { ($1.score, $0.recency, $0.order) < ($0.score, $1.recency, $1.order) }
            .map(\.entry)
    }
}
