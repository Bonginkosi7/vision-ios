import XCTest
@testable import VisionCore

/// Regression coverage for "my tabs disappear when I close the app": only pinned tabs used to be remembered.
final class SessionTabsTests: XCTestCase {

    private func tab(_ url: String, title: String = "", pinned: Bool = false, active: Bool = false) -> (entry: SessionTabs.Entry, isActive: Bool) {
        (SessionTabs.Entry(url: url, title: title, isPinned: pinned), active)
    }

    func test_everyOrdinaryTabIsKept_inOrder_withTheActiveOneMarked() {
        let snapshot = SessionTabs.snapshot(tabs: [
            tab("https://a.example/", title: "A"),
            tab("https://b.example/", title: "B", active: true),
            tab("https://c.example/", title: "C"),
        ])
        XCTAssertEqual(snapshot.entries.map(\.url), ["https://a.example/", "https://b.example/", "https://c.example/"])
        XCTAssertEqual(snapshot.activeIndex, 1)
    }

    func test_aNewTabAndNonWebAddressesAreDropped_andTheActiveIndexFollowsTheRemainingTabs() {
        let snapshot = SessionTabs.snapshot(tabs: [
            tab("", active: false),                        // a blank New Tab
            tab("about:blank"),
            tab("https://a.example/"),
            tab("file:///private/saved.webarchive"),
            tab("https://b.example/", active: true),
        ])
        XCTAssertEqual(snapshot.entries.map(\.url), ["https://a.example/", "https://b.example/"])
        XCTAssertEqual(snapshot.activeIndex, 1, "the active tab is now the second saved one")
    }

    func test_whenTheActiveTabIsANewTab_noActiveIndexIsSaved_soTheNextLaunchOpensAFreshNewTab() {
        let snapshot = SessionTabs.snapshot(tabs: [
            tab("https://a.example/"),
            tab("", active: true),
        ])
        XCTAssertEqual(snapshot.entries.count, 1)
        XCTAssertNil(snapshot.activeIndex)
    }

    func test_pinnedFlagAndTitleSurvive_andAVeryLongTitleIsShortened() {
        let long = String(repeating: "x", count: 500)
        let snapshot = SessionTabs.snapshot(tabs: [tab("https://a.example/", title: long, pinned: true)])
        XCTAssertTrue(snapshot.entries[0].isPinned)
        XCTAssertEqual(snapshot.entries[0].title.count, 200)
    }

    func test_noMoreThanTheLimitIsKept() {
        let many = (0..<(SessionTabs.maxCount + 10)).map { tab("https://site\($0).example/") }
        XCTAssertEqual(SessionTabs.snapshot(tabs: many).entries.count, SessionTabs.maxCount)
    }

    func test_encodeThenDecode_givesTheSameTabsBack() throws {
        let original = SessionTabs.snapshot(tabs: [
            tab("https://a.example/", title: "A", pinned: true),
            tab("https://b.example/", title: "B", active: true),
        ])
        let data = try XCTUnwrap(SessionTabs.encode(original))
        XCTAssertEqual(SessionTabs.decode(data), original)
    }

    func test_decodingDamagedOrStaleData_neverCrashesAndDropsWhatCannotBeReopened() throws {
        XCTAssertNil(SessionTabs.decode(Data("not json".utf8)))

        let stale = SessionTabs.Snapshot(
            entries: [
                .init(url: "javascript:alert(1)", title: "", isPinned: false),
                .init(url: "https://ok.example/", title: "OK", isPinned: false),
            ],
            activeIndex: 1
        )
        let data = try XCTUnwrap(SessionTabs.encode(stale))
        let restored = try XCTUnwrap(SessionTabs.decode(data))
        XCTAssertEqual(restored.entries.map(\.url), ["https://ok.example/"])
        XCTAssertEqual(restored.activeIndex, 0, "the active index moves with the surviving tab")
    }

    func test_anActiveIndexThatPointsAtADroppedTabIsForgotten() throws {
        let stale = SessionTabs.Snapshot(entries: [.init(url: "ftp://bad.example/", title: "", isPinned: false)], activeIndex: 0)
        XCTAssertNil(SessionTabs.sanitize(stale).activeIndex)
    }
}
