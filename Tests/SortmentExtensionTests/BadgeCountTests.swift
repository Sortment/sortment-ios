import XCTest
@testable import SortmentExtension

final class BadgeCountTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "com.sortment.tests.badge.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func plusOne(_ value: Any = "1") -> [AnyHashable: Any] {
        ["aps": ["alert": "hi", "mutable-content": 1], "sortmentMessageId": "m", "sortmentBadgeIncrement": value]
    }

    func testPlusOneBadgesAddToTheCountAndAreShown() {
        let badge = SortmentBadgeCount(defaults: defaults)
        XCTAssertEqual(badge.apply(plusOne()), 1)
        XCTAssertEqual(badge.apply(plusOne()), 2)
        // Through Firebase the key is in `data`; a number works too.
        XCTAssertEqual(badge.apply(["aps": ["mutable-content": 1], "data": ["sortmentMessageId": "m", "sortmentBadgeIncrement": 1]]), 3)
        XCTAssertEqual(badge.count, 3)
    }

    func testANumberBadgeSetsTheCountAndIsLeftToIos() {
        let badge = SortmentBadgeCount(defaults: defaults)
        _ = badge.apply(plusOne())
        _ = badge.apply(plusOne())
        XCTAssertNil(badge.apply(["aps": ["alert": "hi", "badge": 5], "sortmentMessageId": "m"]))
        XCTAssertEqual(badge.count, 5)
        XCTAssertEqual(badge.apply(plusOne()), 6)
        // 0 clears it.
        XCTAssertNil(badge.apply(["aps": ["badge": 0], "sortmentMessageId": "m"]))
        XCTAssertEqual(badge.apply(plusOne()), 1)
    }

    func testResetClearsTheCount() {
        let badge = SortmentBadgeCount(defaults: defaults)
        _ = badge.apply(plusOne())
        badge.reset()
        XCTAssertEqual(badge.count, 0)
        XCTAssertEqual(badge.apply(plusOne()), 1)
    }

    func testLeavesOtherNotificationsAndBadIncrementsAlone() {
        let badge = SortmentBadgeCount(defaults: defaults)
        XCTAssertNil(badge.apply(["aps": ["alert": "hi"], "sortmentMessageId": "m"]))
        XCTAssertNil(badge.apply(plusOne("0")))
        XCTAssertNil(badge.apply(plusOne("-2")))
        XCTAssertNil(badge.apply(plusOne("lots")))
        XCTAssertNil(badge.apply(plusOne(true)))
        // Another sender's notification has no Sortment message id.
        XCTAssertNil(badge.apply(["aps": ["alert": "hi"], "sortmentBadgeIncrement": "1"]))
        XCTAssertEqual(badge.count, 0)
    }

    func testNeedsAnAppGroup() {
        XCTAssertNil(SortmentBadgeCount(appGroup: nil))
        XCTAssertNil(SortmentBadgeCount(appGroup: " "))
        XCTAssertNotNil(SortmentBadgeCount(appGroup: suite))
    }
}
