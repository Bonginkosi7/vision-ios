import XCTest
@testable import VisionCore

final class RecentlyClosedTabsTests: XCTestCase {

    private func entry(_ url: String, _ title: String = "") -> RecentlyClosedTabs.Entry {
        RecentlyClosedTabs.Entry(url: url, title: title)
    }

    func test_theMostRecentlyClosedPageComesFirst() {
        var list: [RecentlyClosedTabs.Entry] = []
        list = RecentlyClosedTabs.adding(entry("https://a.example/", "A"), to: list)
        list = RecentlyClosedTabs.adding(entry("https://b.example/", "B"), to: list)
        XCTAssertEqual(list.map(\.url), ["https://b.example/", "https://a.example/"])
    }

    func test_closingTheSamePageAgain_showsItOnce_atTheTop() {
        var list = [entry("https://a.example/"), entry("https://b.example/")]
        list = RecentlyClosedTabs.adding(entry("https://b.example/", "B again"), to: list)
        XCTAssertEqual(list.map(\.url), ["https://b.example/", "https://a.example/"])
        XCTAssertEqual(list[0].title, "B again")
    }

    func test_aBlankTabOrANonWebAddressIsNeverAdded() {
        let start = [entry("https://a.example/")]
        XCTAssertEqual(RecentlyClosedTabs.adding(entry(""), to: start), start)
        XCTAssertEqual(RecentlyClosedTabs.adding(entry("about:blank"), to: start), start)
        XCTAssertEqual(RecentlyClosedTabs.adding(entry("file:///x.webarchive"), to: start), start)
    }

    func test_theListIsCapped_andTheOldestFallsOff() {
        var list: [RecentlyClosedTabs.Entry] = []
        for index in 0..<(RecentlyClosedTabs.maxCount + 3) {
            list = RecentlyClosedTabs.adding(entry("https://site\(index).example/"), to: list)
        }
        XCTAssertEqual(list.count, RecentlyClosedTabs.maxCount)
        XCTAssertEqual(list.first?.url, "https://site\(RecentlyClosedTabs.maxCount + 2).example/")
        XCTAssertFalse(list.contains { $0.url == "https://site0.example/" })
    }

    func test_removingAReopenedPage() {
        let list = [entry("https://a.example/"), entry("https://b.example/")]
        XCTAssertEqual(RecentlyClosedTabs.removing(url: "https://a.example/", from: list).map(\.url), ["https://b.example/"])
    }

    func test_storedListSurvivesEncodingAndDamagedDataGivesAnEmptyList() throws {
        let list = [entry("https://a.example/", "A"), entry("https://b.example/", "B")]
        let data = try XCTUnwrap(RecentlyClosedTabs.encode(list))
        XCTAssertEqual(RecentlyClosedTabs.decode(data), list)
        XCTAssertEqual(RecentlyClosedTabs.decode(Data("nonsense".utf8)), [])
    }

    func test_aStoredListWithBadOrRepeatedAddressesIsCleaned() throws {
        let messy = [entry("javascript:alert(1)"), entry("https://a.example/"), entry("https://a.example/")]
        let data = try XCTUnwrap(RecentlyClosedTabs.encode(messy))
        XCTAssertEqual(RecentlyClosedTabs.decode(data).map(\.url), ["https://a.example/"])
    }
}
