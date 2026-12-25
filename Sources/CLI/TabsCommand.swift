import Foundation
import WindowPilotCore

/// `windowpilot-cli tabs …`: the browser-tab operations for terminals and agents.
///
/// Sites hidden from models in the app (known mail and banking sites, the user's own list) are
/// left out here too, and addresses are shortened, unless `--all` is given: the
/// output of this command usually ends up in some agent's context.
struct TabsCommand {

    private let service = TabService()
    private let settings = TabSettings.ofApp()

    func run(_ arguments: [String]) {
        var words = arguments.filter { !["--json", "--all", "--yes"].contains($0) }
        let isJSON = arguments.contains("--json")
        let showsAll = arguments.contains("--all")
        let isConfirmed = arguments.contains("--yes")
        let action = words.isEmpty ? "list" : words.removeFirst()

        do {
            switch action {
            case "list", "ls":
                try list(query: nil, isJSON: isJSON, showsAll: showsAll)
            case "search":
                guard !words.isEmpty else { fail("Usage: windowpilot-cli tabs search <words>") }
                try list(query: words.joined(separator: " "), isJSON: isJSON, showsAll: showsAll)
            case "go":
                guard !words.isEmpty else { fail("Usage: windowpilot-cli tabs go <id | words>") }
                try go(words, showsAll: showsAll)
            case "open":
                guard words.count == 1 else { fail("Usage: windowpilot-cli tabs open <address>") }
                try open(words[0])
            case "close":
                let tabs = try find(words)
                try close(tabs, as: .closed, name: tabs.count == 1 ? tabs[0].displayTitle : "Closed together", isConfirmed: isConfirmed)
            case "put-away":
                guard words.count >= 2 else { fail("Usage: windowpilot-cli tabs put-away <name> <id>… [--yes]") }
                try close(try find(Array(words.dropFirst())), as: .putAway, name: words[0], isConfirmed: isConfirmed)
            case "saved":
                saved(isJSON: isJSON, showsAll: showsAll)
            case "restore":
                guard words.count == 1 else { fail("Usage: windowpilot-cli tabs restore <set id>") }
                try restore(words[0])
            case "help", "--help", "-h":
                printTabsHelp()
            default:
                fail("Unknown command: tabs \(action). See 'windowpilot-cli tabs help'.")
            }
        } catch let error as TabBrowserError {
            fail(error.message)
        } catch {
            fail(error.localizedDescription)
        }
    }

    // MARK: Reading

    private func list(query: String?, isJSON: Bool, showsAll: Bool) throws {
        let snapshot = try service.snapshot()
        let visible = { (tab: BrowserTab) in showsAll || settings.modelMaySee(tab) }
        let address = { (tab: BrowserTab) in showsAll ? tab.url : tab.address.redacted }
        let found = query.map { TabSearch.rank(snapshot.groups, query: $0) } ?? snapshot.groups.flatMap(\.tabs)
        let shown = found.filter(visible)

        if isJSON {
            printJSON(shown.map { [
                "id": $0.id, "window": $0.windowID, "title": $0.displayTitle, "address": address($0),
                "group": snapshot.groupName(of: $0), "showing": $0.isActive,
            ] })
        } else if query != nil {
            for tab in shown { print("[\(tab.id)] \(tab.displayTitle) — \(address(tab))") }
        } else {
            for group in snapshot.groups {
                let tabs = group.tabs.filter(visible)
                guard !tabs.isEmpty else { continue }
                print("\(group.name) (\(tabs.count))")
                for tab in tabs { print("  [\(tab.id)] \(tab.displayTitle) — \(address(tab))") }
            }
        }
        if found.count > shown.count {
            printError("\(found.count - shown.count) tab(s) on private sites not listed. Add --all to include them.")
        }
        if query != nil, shown.isEmpty { exit(1) }
    }

    private func saved(isJSON: Bool, showsAll: Bool) {
        let sets = service.store.load().sets.reversed().filter { set in
            showsAll || set.tabs.allSatisfy(settings.modelMaySee)
        }
        if isJSON {
            let date = ISO8601DateFormatter()
            printJSON(sets.map { set in [
                "id": set.id, "kind": set.kind.rawValue, "name": set.name, "date": date.string(from: set.date),
                "pages": set.tabs.map { ["title": $0.title, "address": showsAll ? $0.url : TabAddress($0.url).redacted] },
            ] as [String: Any] })
            return
        }
        if sets.isEmpty { print("Nothing saved.") }
        for set in sets {
            print("[\(set.id)] \(set.kind == .putAway ? "Put away" : "Closed"): \(set.name) (\(set.tabs.count))")
            if set.kind == .putAway { for tab in set.tabs { print("  \(tab.title)") } }
        }
    }

    // MARK: Going

    private func go(_ words: [String], showsAll: Bool) throws {
        let snapshot = try service.snapshot()
        let query = words.joined(separator: " ")
        let match = snapshot.tabs.first { $0.id == query }
            ?? TabSearch.rank(snapshot.groups, query: query).first { showsAll || settings.modelMaySee($0) }
        guard let tab = match else { fail("No tab matches \"\(query)\".") }
        focus(try service.show(tab))
        print("Switched to: \(tab.displayTitle)")
    }

    private func open(_ address: String) throws {
        let (result, window) = try service.open(address)
        focus(window)
        switch result {
        case .switched(let tab): print("Already open, switched to: \(tab.displayTitle)")
        case .opened: print("Opened: \(address)")
        }
    }

    private func restore(_ id: String) throws {
        guard let set = service.store.load().sets.first(where: { $0.id == id }) else { fail("No saved set \(id).") }
        focus(try service.restore(setID: id))
        print("Reopened: \(set.name) (\(set.tabs.count))")
    }

    private func focus(_ window: WindowInfo?) {
        guard let window else { return }
        if !focuser.focus(pid: window.ownerPID, windowID: window.id, windowTitle: window.title, state: window.state) {
            printError("Switched the tab, but couldn't bring its window forward. Check Accessibility permission.")
        }
    }

    // MARK: Closing

    private func find(_ ids: [String]) throws -> [BrowserTab] {
        guard !ids.isEmpty else { fail("Give the IDs of the tabs, as shown by 'windowpilot-cli tabs list'.") }
        let tabs = try service.browser.tabs()
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }.map { id in
            guard let tab = tabs.first(where: { $0.id == id }) else { fail("No tab with ID \(id). Nothing was closed.") }
            if tab.isWebApp { fail("\(TabBrowserError.isWebApp.message) Nothing was closed.") }
            return tab
        }
    }

    /// Lists what would be closed; closes it only with `--yes`.
    private func close(_ tabs: [BrowserTab], as kind: SavedSet.Kind, name: String, isConfirmed: Bool) throws {
        guard isConfirmed else {
            print(kind == .putAway ? "Would save as \"\(name)\" and close:" : "Would close:")
            for tab in tabs { print("  [\(tab.id)] \(tab.displayTitle)") }
            print("Nothing was closed. Ask the user, then run again with --yes.")
            return
        }
        let set = try service.close(tabs, as: kind, name: name)
        print("Closed \(tabs.count) tab(s).")
        if let set { print("To reopen: windowpilot-cli tabs restore \(set.id)") }
    }

    // MARK: Output

    private func printJSON(_ object: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return }
        print(String(decoding: data, as: UTF8.self))
    }

    private func fail(_ message: String) -> Never {
        printError(message)
        exit(1)
    }

    private func printTabsHelp() {
        print("""
        windowpilot-cli tabs — Google Chrome tabs

        COMMANDS:
            tabs [list]                       List open tabs by group
            tabs search <words>               Find tabs by title, site or group
            tabs go <id | words>              Switch to a tab
            tabs open <address>               Switch to a page if it is open, open it if not
            tabs close <id>… [--yes]          Close tabs (can be reopened)
            tabs put-away <name> <id>… [--yes]
                                              Save tabs as a named set and close them
            tabs saved                        List put-away sets and recently closed tabs
            tabs restore <set id>             Reopen one of them

        OPTIONS:
            --json    Machine-readable output (list, search, saved)
            --all     Include sites hidden from the AI (known mail and banking sites, your own list),
                      incognito tabs, and full addresses
            --yes     Really close; without it, 'close' and 'put-away' only list what they would close

        NOTES:
            macOS asks once whether your terminal may control Google Chrome.
        """)
    }
}
