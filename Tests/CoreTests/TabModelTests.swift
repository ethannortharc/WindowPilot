import XCTest
@testable import WindowPilotCore

func makeTab(
    _ id: String, _ url: String, title: String? = nil, window: String = "w1",
    active: Bool = false, isPrivate: Bool = false, isWebApp: Bool = false
) -> BrowserTab {
    BrowserTab(id: id, windowID: window, index: 1, title: title ?? "Page \(id)", url: url, isActive: active, isPrivate: isPrivate, isWebApp: isWebApp)
}

final class TabAddressTests: XCTestCase {

    func testKeyIgnoresWhatDoesNotChangeThePage() {
        let key = TabAddress("https://www.example.com/a/?b=2&a=1").key
        XCTAssertEqual(TabAddress("http://example.com/a?a=1&b=2&utm_source=x#section").key, key)
        XCTAssertNotEqual(TabAddress("https://example.com/a?a=1&b=3").key, key)
    }

    func testKeyKeepsRoutesInFragment() {
        XCTAssertNotEqual(TabAddress("https://app.test/#/one").key, TabAddress("https://app.test/#/two").key)
    }

    func testRedactionDropsEverythingSecretInAnAddress() {
        let redacted = TabAddress("https://user:pw@example.com/reset/a8f3kd92mfk30skd93kf83/done?token=secret#frag").redacted
        XCTAssertEqual(redacted, "example.com/reset/…/done")
    }

    func testRedactionKeepsReadableSlugs() {
        XCTAssertEqual(TabAddress("https://example.com/2026/best-window-managers-for-mac").redacted,
                       "example.com/2026/best-window-managers-for-mac")
    }

    func testSiteOfOddAddresses() {
        XCTAssertEqual(TabAddress("chrome://settings/privacy").site, "chrome://settings")
        XCTAssertEqual(TabAddress("file:///Users/me/a.html").site, "Local file")
        XCTAssertEqual(TabAddress("http://localhost:3000/x").site, "localhost:3000")
        XCTAssertEqual(TabAddress("").site, "")
    }
}

final class TabTopicTests: XCTestCase {

    func testLongestMatchWins() {
        XCTAssertEqual(TabTopic.of(TabAddress("https://mail.google.com/mail/u/0")), .mail)
        XCTAssertEqual(TabTopic.of(TabAddress("https://google.com/maps/place/x")), .travel)
        XCTAssertNil(TabTopic.of(TabAddress("https://google.com/search?q=x")))
        XCTAssertEqual(TabTopic.of(TabAddress("http://localhost:3000")), .dev)
    }

    func testUnlistedBanksCountAsFinance() {
        XCTAssertEqual(TabTopic.of(TabAddress("https://online.smalltownbank.example")), .finance)
    }

    func testMailAndMoneyWinOverTheSiteTheyBelongTo() {
        for mail in ["mail.notion.so", "mail.sohu.com", "outlook.cloud.microsoft", "qiye.aliyun.com", "app.tuta.com",
                     "webmail.corp.example", "mail.corp.example:8443", "corp.example/owa/", "www.icloud.com/mail/"] {
            XCTAssertEqual(TabTopic.of(TabAddress("https://" + mail)), .mail, mail)
        }
        for money in ["www.hsbc.com.hk", "pnc.com", "truist.com", "secure.ally.com", "ccb.com", "boc.cn", "abchina.com",
                      "sofi.com", "wealthfront.com", "quickbooks.intuit.com", "my.smallcreditunion.example"] {
            XCTAssertEqual(TabTopic.of(TabAddress("https://" + money)), .finance, money)
        }
        XCTAssertEqual(TabTopic.of(TabAddress("https://notion.so/x")), .work)
        XCTAssertEqual(TabTopic.of(TabAddress("https://docs.stripe.com/api")), .dev)
    }

    func testOnlyListedDomainsThemselvesAreWellKnown() {
        XCTAssertTrue(TabTopic.isWellKnown(domain: "github.com"))
        XCTAssertFalse(TabTopic.isWellKnown(domain: "attacker.github.io"))
        XCTAssertFalse(TabTopic.isWellKnown(domain: ""))
    }
}

final class TabGrouperTests: XCTestCase {

    func testWithoutMemoryGroupsByTopicThenSite() {
        let groups = TabGrouper.arrange([
            makeTab("1", "https://github.com/a"), makeTab("2", "https://unlisted.example/a"),
            makeTab("3", "https://unlisted.example/b"), makeTab("4", "https://alone.example"),
            makeTab("5", "https://secret.example", isPrivate: true),
        ])
        XCTAssertEqual(groups.map(\.name), ["Development", "unlisted.example", "Other", "Incognito"])
    }

    func testRememberedArrangementComesFirstAndKeepsItsOrder() {
        let remembered = TabGrouping(groups: [
            .init(name: "Trip", pages: ["booking.com/kyoto"]), .init(name: "House", pages: ["zillow.com/1"]),
        ])
        let groups = TabGrouper.arrange([
            makeTab("1", "https://zillow.com/1"), makeTab("2", "https://booking.com/kyoto"),
            makeTab("3", "https://zillow.com/2"),
        ], remembered: remembered)
        XCTAssertEqual(groups.map(\.name), ["Trip", "House"])
        XCTAssertEqual(groups[1].tabs.map(\.id), ["1", "3"], "a new page joins its site's only group")
    }

    func testSiteSpreadOverGroupsGivesNoHint() {
        let remembered = TabGrouping(groups: [
            .init(name: "A", pages: ["github.com/a"]), .init(name: "B", pages: ["github.com/b"]),
        ])
        let groups = TabGrouper.arrange([makeTab("1", "https://github.com/c")], remembered: remembered)
        XCTAssertEqual(groups.map(\.name), ["Development"])
    }

    func testEveryTabAppearsExactlyOnce() {
        let tabs = (0..<60).map { makeTab("\($0)", "https://site\($0 % 13).example/\($0)", isPrivate: $0 % 9 == 0) }
        let placed = TabGrouper.arrange(tabs).flatMap(\.tabs).map(\.id)
        XCTAssertEqual(placed.count, tabs.count)
        XCTAssertEqual(Set(placed), Set(tabs.map(\.id)))
    }

    func testUnplacedCountsOnlyPagesWithoutAnyHint() {
        let remembered = TabGrouping(groups: [.init(name: "A", pages: ["github.com/a"])])
        let unplaced = TabGrouper.unplaced([
            makeTab("1", "https://github.com/z"), makeTab("2", "https://new.example"),
            makeTab("3", "https://hidden.example", isPrivate: true),
        ], in: remembered)
        XCTAssertEqual(unplaced.map(\.id), ["2"])
    }
}

final class TabSearchTests: XCTestCase {

    private let groups = [
        TabGroup(name: "京都旅行", tabs: [
            makeTab("1", "https://booking.com/city", title: "Kyoto hotels"),
            makeTab("2", "https://xiaohongshu.com/1", title: "五日游攻略"),
        ]),
        TabGroup(name: "Work", tabs: [
            makeTab("3", "https://github.com/acme/hotels", title: "Pull request #12"),
            makeTab("4", "https://docs.google.com/document", title: "My hotel notes"),
        ]),
    ]

    func testTitleBeatsSiteBeatsPath() {
        XCTAssertEqual(TabSearch.rank(groups, query: "hotel").map(\.id), ["1", "4", "3"])
    }

    func testEveryWordMustMatch() {
        XCTAssertEqual(TabSearch.rank(groups, query: "kyoto booking").map(\.id), ["1"])
        XCTAssertTrue(TabSearch.rank(groups, query: "kyoto github").isEmpty)
    }

    func testGroupNameAndFullWidthLettersMatch() {
        XCTAssertEqual(TabSearch.rank(groups, query: "京都").map(\.id), ["1", "2"])
        XCTAssertEqual(TabSearch.rank(groups, query: "ＫＹＯＴＯ").map(\.id), ["1"])
    }

    func testBlankQueryMatchesNothing() {
        XCTAssertTrue(TabSearch.rank(groups, query: "  ").isEmpty)
    }
}

final class TabMatcherTests: XCTestCase {

    private let tabs = [
        makeTab("mail", "https://mail.google.com/mail/u/0/#inbox"),
        makeTab("pr", "https://github.com/acme/app/pull/12?tab=files"),
        makeTab("private", "https://secret.example/", isPrivate: true),
        makeTab("video1", "https://youtube.com/watch?v=one"),
    ]

    func testSiteRootFindsAnyPageOfThatSite() {
        XCTAssertEqual(TabMatcher.openTab(for: "mail.google.com", in: tabs)?.id, "mail")
    }

    func testPageMatchesDespiteQuery() {
        XCTAssertEqual(TabMatcher.openTab(for: "https://www.github.com/acme/app/pull/12/", in: tabs)?.id, "pr")
    }

    func testDifferentQueryIsADifferentPage() {
        XCTAssertNil(TabMatcher.openTab(for: "https://youtube.com/watch?v=two", in: tabs))
        XCTAssertEqual(TabMatcher.openTab(for: "https://youtube.com/watch?v=one", in: tabs)?.id, "video1")
    }

    func testDeeperPageIsNotSatisfiedByAnotherPageOfTheSite() {
        XCTAssertNil(TabMatcher.openTab(for: "https://github.com/acme/other", in: tabs))
    }

    func testIncognitoTabNeverStandsIn() {
        XCTAssertNil(TabMatcher.openTab(for: "https://secret.example", in: tabs))
    }
}

final class ChromeBridgeTests: XCTestCase {

    func testPicksTheUsersChromeNotAnAutomatedOne() {
        XCTAssertTrue(ChromeBridge.accepts(arguments: ["/Chrome"], dataDirectory: nil))
        XCTAssertFalse(ChromeBridge.accepts(arguments: ["/Chrome", "--user-data-dir=/tmp/mcp"], dataDirectory: nil))
        XCTAssertFalse(ChromeBridge.accepts(arguments: ["/Chrome", "--headless=new"], dataDirectory: nil))
        XCTAssertTrue(ChromeBridge.accepts(arguments: ["/Chrome", "--user-data-dir=/tmp/x"], dataDirectory: "/tmp/x"))
        XCTAssertFalse(ChromeBridge.accepts(arguments: ["/Chrome"], dataDirectory: "/tmp/x"))
    }

    func testWindowsWithTheSameFrameAreToldApartByTitleThenOrder() {
        let frame = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let windows = [
            WindowSnapshotEntry(id: 1, pid: 9, bounds: frame, layer: 0, title: "Front"),
            WindowSnapshotEntry(id: 2, pid: 9, bounds: frame, layer: 0, title: "Kyoto hotels - Google Chrome"),
            WindowSnapshotEntry(id: 3, pid: 8, bounds: frame, layer: 0, title: "Kyoto hotels"),
        ]
        func match(_ title: String) -> UInt32? {
            ChromeBridge.match(bounds: frame, title: title, pid: 9, onScreen: windows, all: windows)?.id
        }
        XCTAssertEqual(match("Kyoto hotels"), 2)
        XCTAssertEqual(match("Something else"), 1)
        XCTAssertNil(ChromeBridge.match(bounds: .init(x: 5, y: 5, width: 9, height: 9), title: "", pid: 9, onScreen: windows, all: windows))
    }
}

final class OverviewLayoutTests: XCTestCase {

    func testBoxesNeverOverlapAndStayInside() {
        for width in stride(from: CGFloat(200), through: 2600, by: 300) {
            let layout = OverviewLayout(tabCounts: [5, 23, 1, 9, 10, 2, 41, 3], width: width)
            for (i, a) in layout.boxes.enumerated() {
                XCTAssertLessThanOrEqual(a.frame.maxX, layout.size.width + 0.5)
                XCTAssertLessThanOrEqual(a.frame.maxY, layout.size.height + 0.5)
                for b in layout.boxes[(i + 1)...] {
                    XCTAssertFalse(a.frame.insetBy(dx: 1, dy: 1).intersects(b.frame), "width \(width)")
                }
                for row in a.rows {
                    XCTAssertTrue(CGRect(origin: .zero, size: a.frame.size).insetBy(dx: -0.5, dy: -0.5).contains(row))
                }
            }
        }
    }

    func testLongGroupSpreadsOverColumns() {
        let layout = OverviewLayout(tabCounts: [20], width: 1800)
        XCTAssertEqual(Set(layout.boxes[0].rows.map(\.minX)).count, 3)
    }

    func testNoGroups() {
        XCTAssertEqual(OverviewLayout(tabCounts: [], width: 1000).boxes.count, 0)
    }

    func testArrowsFollowThePicture() {
        // Two columns of two rows: 0 2 / 1 3
        let frames = [(0, 0), (0, 50), (300, 0), (300, 50)].map { CGRect(x: $0.0, y: $0.1, width: 280, height: 42) }
        XCTAssertEqual(OverviewLayout.neighbor(of: 0, direction: .down, in: frames), 1)
        XCTAssertEqual(OverviewLayout.neighbor(of: 1, direction: .right, in: frames), 3)
        XCTAssertEqual(OverviewLayout.neighbor(of: 3, direction: .up, in: frames), 2)
        XCTAssertNil(OverviewLayout.neighbor(of: 0, direction: .left, in: frames))
    }
}
