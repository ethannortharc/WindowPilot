import XCTest
@testable import WindowPilotCore

private func window(_ id: UInt32, pid: Int32, _ title: String, _ state: WindowState = .normal) -> WindowInfo {
    WindowInfo(id: id, ownerPID: pid, title: title, bounds: CGRect(x: 0, y: 0, width: 800, height: 600), state: state)
}

private func node(_ pid: Int32, _ windows: [WindowInfo]) -> AppNode {
    AppNode(id: pid, name: "process \(pid)", bundleIdentifier: nil, windows: windows)
}

private func running(
    _ pid: Int32, _ name: String, path: String? = nil, isRegular: Bool = true, isHidden: Bool = false
) -> RunningApp {
    RunningApp(
        pid: pid, name: name, bundleIdentifier: "test." + name.lowercased(),
        path: path ?? "/Applications/\(name).app", isRegular: isRegular, isHidden: isHidden
    )
}

private func installed(_ name: String, path: String? = nil, otherNames: [String] = []) -> InstalledApp {
    InstalledApp(
        path: path ?? "/Applications/\(name).app", name: name,
        bundleIdentifier: "test." + name.lowercased(), otherNames: otherNames
    )
}

private let twoDesktops = [
    Desktop(id: 1, number: 1, display: "A", isCurrent: true),
    Desktop(id: 30, number: nil, display: "A", isCurrent: false),
    Desktop(id: 2, number: 2, display: "A", isCurrent: false),
]

// MARK: - Where things are

final class DesktopMapTests: XCTestCase {

    func testDesktopsAreCountedAcrossDisplaysWithoutFullScreenOnes() {
        func space(_ id: UInt64, type: Int = 0) -> [String: Any] { ["id64": id, "type": type] }
        let displays: [[String: Any]] = [
            ["Display Identifier": "A", "Current Space": space(30, type: 4), "Spaces": [space(1), space(30, type: 4), space(5)]],
            ["Display Identifier": "B", "Current Space": space(4), "Spaces": [space(4)]],
        ]
        let desktops = DesktopMap.desktops(from: displays)
        XCTAssertEqual(desktops.map(\.number), [1, nil, 2, 3])
        XCTAssertEqual(desktops.map(\.isCurrent), [false, true, false, true])
        XCTAssertEqual(desktops.map(\.display), ["A", "A", "A", "B"])
    }

    func testWindowOnEveryDesktopCountsForTheVisibleOne() {
        XCTAssertEqual(DesktopMap.home(of: [2, 1], in: twoDesktops), 1)
        XCTAssertEqual(DesktopMap.home(of: [2], in: twoDesktops), 2)
        XCTAssertNil(DesktopMap.home(of: [], in: twoDesktops))
    }
}

// MARK: - Grouping

final class AppGrouperTests: XCTestCase {

    func testOneBoxPerPlace() {
        let map = DesktopMap(desktops: twoDesktops, windows: [10: 1, 20: 2, 30: 30, 40: 2, 50: 1])
        let groups = AppGrouper.groups(
            windows: [
                node(1, [window(10, pid: 1, "notes.txt")]), node(2, [window(20, pid: 2, "Inbox")]),
                node(3, [window(30, pid: 3, "Film")]), node(4, [window(40, pid: 4, "Later", .minimized)]),
                node(5, [window(50, pid: 5, "Hidden one")]),
            ],
            running: [
                running(1, "Editor"), running(2, "Mail"), running(3, "Player"), running(4, "Chat"),
                running(5, "Hub", isHidden: true), running(6, "Calendar"),
            ],
            desktops: map
        )
        XCTAssertEqual(groups.map(\.name), ["Desktop 1", "Desktop 2", "Full Screen", "Minimized or Hidden", "No Open Window"])
        XCTAssertEqual(groups.map { $0.entries.map(\.appName) }, [["Editor"], ["Mail"], ["Player"], ["Chat", "Hub"], ["Calendar"]])
        // Only a desktop the user is not on is somewhere to go.
        XCTAssertEqual(groups.map(\.destination), [nil, 2, nil, nil, nil])
    }

    func testDesktopIsEnteredThroughTheWindowUsedLast() {
        let map = DesktopMap(desktops: twoDesktops, windows: [10: 1, 20: 2, 21: 2])
        let groups = AppGrouper.groups(
            windows: [node(1, [window(10, pid: 1, "a")]), node(2, [window(20, pid: 2, "b"), window(21, pid: 2, "c")])],
            running: [running(1, "Browser"), running(2, "Mail")], desktops: map
        )
        XCTAssertEqual(groups[1].entrance(recent: [10, 21, 20])?.window?.id, 21)
        XCTAssertEqual(groups[1].entrance(recent: [10])?.window?.id, 20)
    }

    func testDisplayIsNamedOnlyWhenThereAreSeveral() {
        let desktops = [
            Desktop(id: 1, number: 1, display: "A", isCurrent: true), Desktop(id: 2, number: 2, display: "B", isCurrent: true),
        ]
        func names(_ desktops: [Desktop]) -> [String] {
            AppGrouper.groups(
                windows: [node(1, [window(10, pid: 1, "a"), window(11, pid: 1, "b")])], running: [running(1, "Editor")],
                desktops: DesktopMap(desktops: desktops, windows: [10: 1, 11: 2]), displayNames: ["A": "Built-in", "B": "Studio"]
            ).map(\.name)
        }
        XCTAssertEqual(names(desktops), ["Desktop 1 · Built-in", "Desktop 2 · Studio"])
        XCTAssertEqual(names([desktops[0]]), ["Desktop 1", "Other Windows"])
    }

    func testOrderDoesNotFollowTitles() {
        func order(_ titles: [String]) -> [UInt32?] {
            AppGrouper.groups(
                windows: [node(1, [window(12, pid: 1, titles[0]), window(11, pid: 1, titles[1])])],
                running: [running(1, "Terminal")], desktops: DesktopMap()
            ).flatMap(\.entries).map { $0.window?.id }
        }
        XCTAssertEqual(order(["a", "z"]), [11, 12])
        XCTAssertEqual(order(["z", "a"]), [11, 12])
    }

    func testHelpersShowOnlyWindowsWithATitle() {
        let groups = AppGrouper.groups(
            windows: [node(1, [window(10, pid: 1, "Untitled")]), node(2, [window(20, pid: 2, "Settings")]), node(3, [window(30, pid: 3, "x")])],
            running: [running(1, "Helper", isRegular: false), running(2, "MenuExtra", isRegular: false)],
            desktops: DesktopMap()
        )
        XCTAssertEqual(groups.flatMap(\.entries).map(\.appName), ["MenuExtra"])
    }

    func testTitleIsLeftOutWhenItSaysNothing() {
        let groups = AppGrouper.groups(
            windows: [node(1, [window(1, pid: 1, "Music"), window(2, pid: 1, "Untitled"), window(3, pid: 1, "Album")])],
            running: [running(1, "Music")], desktops: DesktopMap()
        )
        XCTAssertEqual(groups.flatMap(\.entries).map(\.detail), ["", "", "Album"])
    }

    func testSecondCopyWithoutWindowsIsNotOffered() {
        let groups = AppGrouper.groups(
            windows: [node(1, [window(10, pid: 1, "Page")])],
            running: [running(1, "Chrome"), running(2, "Chrome")], desktops: DesktopMap()
        )
        XCTAssertEqual(groups.map(\.name), ["Windows"])
    }

    func testClosedAppsLeaveOutRunningOnesWhereverTheyRunFrom() {
        let closed = AppGrouper.closed(
            [installed("Safari"), installed("Xcode"), installed("Xcode", path: "/Applications/Xcode-beta.app"), installed("Maps")],
            running: [running(1, "Safari", path: "/System/Volumes/Safari.app"), running(2, "Xcode")]
        )
        // Same bundle ID as the running Xcode, but another app to open.
        XCTAssertEqual(closed.map(\.path), ["/Applications/Xcode-beta.app", "/Applications/Maps.app"])
    }

    func testMenuBarAppCanBeOpenedUnlessItsWindowIsShown() {
        let apps = [running(1, "Tunnel", isRegular: false), running(2, "Clock", isRegular: false)]
        let groups = AppGrouper.groups(
            windows: [node(2, [window(20, pid: 2, "World Clock")])], running: apps, desktops: DesktopMap()
        )
        let closed = AppGrouper.closed([installed("Tunnel"), installed("Clock")], running: apps, groups: groups)
        XCTAssertEqual(closed.map(\.appName), ["Tunnel"])
    }
}

// MARK: - Search

final class AppSearchTests: XCTestCase {

    private func entries(_ apps: [(name: String, titles: [String])], closed: [InstalledApp] = []) -> [AppEntry] {
        var id: UInt32 = 0
        let nodes = apps.enumerated().map { index, app in
            node(Int32(index), app.titles.map { title in id += 1; return window(id, pid: Int32(index), title) })
        }
        let running = apps.enumerated().map { WindowPilotCoreTests.running(Int32($0), $1.name) }
        return AppGrouper.groups(windows: nodes, running: running, desktops: DesktopMap()).flatMap(\.entries)
            + AppGrouper.closed(closed, running: running)
    }

    func testAppNameBeatsATitleThatMentionsIt() {
        let all = entries([("Browser", ["Figma: a design tool"])], closed: [installed("Figma")])
        XCTAssertEqual(AppSearch.rank(all, query: "figma").map(\.appName), ["Figma", "Browser"])
    }

    func testOpenWindowComesBeforeAnAppToOpen() {
        let all = entries([("Notes", ["Shopping"])], closed: [installed("Notability")])
        XCTAssertEqual(AppSearch.rank(all, query: "not").map(\.appName), ["Notes", "Notability"])
    }

    func testTiesGoToTheWindowUsedLast() {
        let all = entries([("Terminal", ["one", "two", "three"])])
        XCTAssertEqual(AppSearch.rank(all, query: "term", recent: [3, 1]).map(\.detail), ["three", "one", "two"])
    }

    func testNameAndTitleTogether() {
        let all = entries([("Terminal", ["design", "website"]), ("Browser", ["design"])])
        XCTAssertEqual(AppSearch.rank(all, query: "term design").map(\.detail), ["design"])
        XCTAssertTrue(AppSearch.rank(all, query: "  ").isEmpty)
    }

    func testNamesAreFoundTheWayPeopleTypeThem() {
        let apps = [
            installed("微信", otherNames: ["WeChat"]), installed("音乐"), installed("Google Chrome"),
            installed("Notes", otherNames: ["备忘录"]),
        ]
        let all = AppGrouper.closed(apps, running: [])
        func best(_ query: String) -> String? { AppSearch.rank(all, query: query).first?.appName }
        XCTAssertEqual(best("weixin"), "微信")
        XCTAssertEqual(best("wx"), "微信")
        XCTAssertEqual(best("wechat"), "微信")
        XCTAssertEqual(best("微"), "微信")
        XCTAssertEqual(best("yinyue"), "音乐", "read as a word, not character by character")
        XCTAssertEqual(best("gc"), "Google Chrome")
        XCTAssertEqual(best("chrome"), "Google Chrome")
        XCTAssertEqual(best("beiwang"), "Notes")
    }
}

// MARK: - What is installed

final class AppCatalogTests: XCTestCase {

    private var folder = ""

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "windowpilot-apps-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func makeApp(_ path: String, id: String, strings: [String: [String: String]] = [:]) throws {
        let contents = folder + "/" + path + "/Contents"
        try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": id] as NSDictionary).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
        for (language, names) in strings {
            let resources = contents + "/Resources/\(language).lproj"
            try FileManager.default.createDirectory(atPath: resources, withIntermediateDirectories: true)
            try (names as NSDictionary).write(to: URL(fileURLWithPath: resources + "/InfoPlist.strings"))
        }
    }

    func testFindsAppsInSubfoldersButNotInsideApps() throws {
        try makeApp("Paint.app", id: "test.paint")
        try makeApp("Paint.app/Contents/Helpers/Updater.app", id: "test.updater")
        try makeApp("Tools/Sub/Deep.app", id: "test.deep")
        let found = AppCatalog.scan(folders: [folder, folder + "/missing"], languages: ["en"])
        XCTAssertEqual(found.map(\.bundleIdentifier), ["test.paint", "test.deep"])
    }

    func testKnowsNamesInEveryPreferredLanguage() throws {
        try makeApp("Paint.app", id: "test.paint", strings: [
            "en": ["CFBundleDisplayName": "Paint"], "zh-Hans": ["CFBundleDisplayName": "画图"], "fr": ["CFBundleDisplayName": "Peinture"],
        ])
        let closed = AppGrouper.closed(AppCatalog.scan(folders: [folder], languages: ["en-US", "zh-Hans-US"]), running: [])
        XCTAssertEqual(AppSearch.rank(closed, query: "画图").count, 1)
        XCTAssertEqual(AppSearch.rank(closed, query: "huatu").count, 1)
        XCTAssertEqual(AppSearch.rank(closed, query: "peinture").count, 0)
    }

    func testDockOrderIsKeptAndUnknownTilesAreSkipped() {
        let apps = [installed("Mail"), installed("Maps")]
        let tiles: [[String: Any]] = [
            ["tile-data": ["bundle-identifier": "test.maps"]],
            ["tile-data": ["bundle-identifier": "test.gone"]],
            ["tile-type": "spacer-tile"],
            ["tile-data": ["file-data": ["_CFURLString": "file:///Applications/Mail.app/"]]],
        ]
        XCTAssertEqual(AppCatalog.dockApps(tiles: tiles, in: apps).map(\.name), ["Maps", "Mail"])
    }
}
